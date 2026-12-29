#!/usr/bin/env python
# platform: host-agnostic
"""A folder's listing is right while other programs list and change that folder.

usage: listing.py [options] DIR

DIR is a folder on the filesystem under test, empty or absent; everything happens in it, and it is emptied again when
all is well. Nothing else is needed: no image, no mount command, no daemon. It runs as a user, under python 2.7 or 3, on
macOS and Linux, and prints TAP; exit 1 if any check fails, 2 if it could not check. A name counts against a listing
only if nobody touched that file while it was listed: missing, shown twice, or never made at all. "." and ".." are
shown once each.

On a Mac it runs only in a throwaway guest (LINUXFS_DISPOSABLE_GUEST=1; exit 77 anywhere else). Never set that on a Mac
anyone uses: on 10.9.5, link and unlink of one file on a macFUSE volume at the same moment hung both programs in the
kernel, and whoever looked into that folder after them, until a reboot.

  --label NAME     put before every check's name (default: none)
  --seconds N      how long the listers and the changers run against each other (default 120)
  --files N        untouched files in the big folder (default 4000)
  --listers N      programs listing at once (default 3)
  --rounds N       folders removed and copied while being listed (default 4)
  --one-handle     Linux only: the listers in one program share a single open folder, each with its own place in it
                   (lseek, then getdents64). macFUSE does that to every program on a Mac: all openers of a folder
                   share one FUSE handle. Linux's FUSE gives each opener its own, so without this a filesystem that
                   mixes its readers up looks right on Linux
  --only NAME,...  sizes, types, rewind, pause, two, seek, seekchanged, changing, commands (default: all, but with
                   --one-handle neither sizes nor commands, which have no use for it, and on a Mac not seekchanged,
                   which 10.9's own HFS+ fails: readdir says EINVAL after a seekdir into a folder that has changed)
"""
from __future__ import print_function
import ctypes, ctypes.util, errno, json, os, random, re, shutil, stat, struct, subprocess, sys, tempfile, threading, time, traceback

MAC = sys.platform == 'darwin'


def guest_only(name):
    """On a Mac, only where nothing is lost if the kernel hangs."""
    if MAC and os.environ.get('LINUXFS_DISPOSABLE_GUEST') != '1':
        print('%s: programs that change the same names at once can hang 10.9 in the kernel on a macFUSE volume, until a reboot: on a Mac it '
              'runs only where LINUXFS_DISPOSABLE_GUEST=1 says this one is a throwaway guest -- skipping' % name)
        sys.exit(77)


libc = ctypes.CDLL(None, use_errno=True)


def sym(*names):
    for n in names:
        try:
            return getattr(libc, n)
        except AttributeError:
            pass
    sys.stderr.write('listing.py: libc has none of %s\n' % ', '.join(names))
    sys.exit(2)


def fn(result, args, *names):
    f = sym(*names)
    f.restype, f.argtypes = result, args
    return f


P, I, L = ctypes.c_void_p, ctypes.c_int, ctypes.c_long
if MAC:
    # platform: 10.9's libc keeps the 32-bit-inode calls under the plain names; an i386 process has a third spelling
    c_open = fn(P, [ctypes.c_char_p], 'opendir$INODE64', 'opendir$INODE64$UNIX2003', 'opendir')
    c_read = fn(P, [P], 'readdir$INODE64', 'readdir')
    c_tell = fn(L, [P], 'telldir$INODE64', 'telldir')
    c_seek = fn(None, [P, L], 'seekdir$INODE64', 'seekdir$INODE64$UNIX2003', 'seekdir')
    c_rewind = fn(None, [P], 'rewinddir$INODE64', 'rewinddir$INODE64$UNIX2003', 'rewinddir')
    c_close = fn(I, [P], 'closedir', 'closedir$UNIX2003')
    HEAD, NAME = '=QQHHB', 21
else:
    c_open, c_read = fn(P, [ctypes.c_char_p], 'opendir'), fn(P, [P], 'readdir64')
    c_tell, c_seek = fn(L, [P], 'telldir'), fn(None, [P, L], 'seekdir')
    c_rewind, c_close = fn(None, [P], 'rewinddir'), fn(I, [P], 'closedir')
    HEAD, NAME = '=QqHB', 19
    c_syscall = fn(L, [L, I, P, L], 'syscall')
    GETDENTS = {'x86_64': 217}.get(os.uname()[4], 61)


def text(b):
    return b if isinstance(b, str) else b.decode('utf-8', 'surrogateescape')


class Stream(object):
    """An opendir() stream."""
    def __init__(self, path):
        self.d = c_open(path.encode())
        if not self.d:
            raise OSError(ctypes.get_errno(), 'opendir ' + path)

    def read(self):
        ctypes.set_errno(0)
        e = c_read(self.d)
        if not e:
            if ctypes.get_errno():
                raise OSError(ctypes.get_errno(), 'readdir')
            return None
        head = struct.unpack(HEAD, ctypes.string_at(e, struct.calcsize(HEAD)))
        return text(ctypes.string_at(e + NAME)), head[-1]

    def tell(self):
        return c_tell(self.d)

    def seek(self, where):
        c_seek(self.d, where)

    def rewind(self):
        c_rewind(self.d)

    def close(self):
        c_close(self.d)


class Shared(object):
    """One reader of an open folder that others read through the same descriptor, keeping its own place."""
    handles, guard = {}, threading.Lock()

    def __init__(self, path):
        with Shared.guard:
            h = Shared.handles.get(path)
            if not h:
                h = Shared.handles[path] = [os.open(path, os.O_RDONLY), 0, threading.Lock()]
            h[1] += 1
        self.path, self.h, self.pos, self.got = path, h, 0, []

    def read(self):
        if not self.got:
            buf = ctypes.create_string_buffer(8192)
            with self.h[2]:
                os.lseek(self.h[0], self.pos, os.SEEK_SET)
                n = c_syscall(GETDENTS, self.h[0], ctypes.cast(buf, P), len(buf))
            if n < 0:
                raise OSError(ctypes.get_errno(), 'getdents64')
            at = 0
            while at < n:
                _, nxt, size, kind = struct.unpack_from(HEAD, buf, at)
                self.got.append((text(buf.raw[at + NAME:at + size].split(b'\0')[0]), kind, nxt))
                at += size
            if not self.got:
                return None
        name, kind, self.pos = self.got.pop(0)
        return name, kind

    def tell(self):
        return self.pos

    def seek(self, where):
        self.pos, self.got = where, []

    def rewind(self):
        self.seek(0)

    def close(self):
        with Shared.guard:
            self.h[1] -= 1
            if not self.h[1]:
                os.close(self.h[0])
                del Shared.handles[self.path]


def rest(s, most=None):
    out = []
    while most is None or len(out) < most:
        e = s.read()
        if e is None:
            break
        out.append(e[0])
    return out


def whole(opener, path):
    s = opener(path)
    try:
        return rest(s)
    finally:
        s.close()


def wrong(names, keep, dots=True, changing=False, may_missing=False):
    """What is wrong with a listing of a folder whose untouched files are the set KEEP: '' if nothing."""
    seen, bad = {}, []
    for n in names:
        seen[n] = seen.get(n, 0) + 1
    must = set(keep) | (set(['.', '..']) if dots else set())
    missing = sorted(n for n in must if n not in seen) if not may_missing else []
    twice = sorted(n for n in seen if seen[n] > 1)
    alien = sorted(n for n in seen if n not in must and not (changing and churned(n)))
    for what, them in (('missing', missing), ('twice', twice), ('never made', alien)):
        if them:
            bad.append('%d %s (%s%s)' % (len(them), what, them[0][:40], ', ...' if len(them) > 1 else ''))
    return '; '.join(bad)


def keepname(i):
    """Untouched files' names: every length from 16 to 255, so that a piece of a listing ends anywhere in one."""
    n = '%04x-keep-%06d' % (i * 40503 & 0xffff, i)
    return n + ('x' * (255 - len(n)) if i % 97 == 0 else 'x' * (i * 7 % 40))


def touch(path):
    os.close(os.open(path, os.O_CREAT | os.O_WRONLY, 0o644))


def fill(d, names):
    if not os.path.isdir(d):
        os.makedirs(d)
    for n in names:
        touch(os.path.join(d, n))


def churned(name):
    return re.match(r'^[0-9a-f]{4}-churn-([0-9a-f]{8}y{0,59}|late[0-9]+)\Z', name)


def latecomer(i):
    return '%04x-churn-late%d' % (i * 9973 & 0xffff, i)


def churnname(rng):
    """Sorts and hashes anywhere, so that changes land before, between and after the untouched files."""
    return '%04x-churn-%08x' % (rng.getrandbits(16), rng.getrandbits(32)) + 'y' * rng.randrange(60)


# ---- the programs that run against each other: listing.py ROLE DIR STOP ARG

def ready(stop):
    touch('%s.ready%d' % (stop, os.getpid()))


clock = getattr(time, 'monotonic', time.time)


def await_start(stop):
    ready(stop)
    deadline = clock() + 180
    while not os.path.exists(stop + '.start'):
        if os.path.exists(stop):
            return
        if clock() >= deadline:
            raise RuntimeError('no start signal')
        time.sleep(0.001)


def record(interval):
    now = clock()
    interval[0] = interval[0] or now
    interval[1] = now


def role_list(d, stop, arg):
    """List D over and over until STOP exists, and twice at least, by the ways programs do; ARG has the names, and how."""
    keep = arg['keep']
    counts = [0] * arg['threads']
    out = {'lists': 0, 'threads': counts, 'bad': 0, 'first': '', 'seen_churn': [], 'command_lists': 0,
           'known_churn': arg.get('known_churn', [])}
    out['intervals'] = [[None, None] for _ in counts]
    timed = arg.get('timed')
    if timed:
        await_start(stop)
    guard = threading.Lock()
    seen_churn = set()

    def loop(i):
        try:
            while (not timed and counts[i] < 2) or not os.path.exists(stop):
                try:
                    dots = bool(arg['one'] or (arg['k'] + i) % 2)
                    names = whole(Shared if arg['one'] else Stream, d) if dots else os.listdir(d)
                    w = wrong(names, keep, dots, arg.get('changing'), arg.get('goes'))
                except (OSError, IOError) as e:
                    if arg.get('goes') and counts[i] >= 2 and e.errno in (errno.ENOENT, errno.EINVAL, errno.ENOTDIR, errno.ESTALE):
                        if os.path.basename(d) not in os.listdir(os.path.dirname(d)):
                            return
                    raise
                with guard:
                    seen_churn.update(n for n in names if churned(n))
                    if w:
                        out['bad'] += 1
                        out['first'] = out['first'] or w
                    if timed and os.path.exists(stop):
                        return
                    record(out['intervals'][i])
                    counts[i] += 1
                    out['lists'] += 1
                    if os.path.exists(stop + '.start') and os.path.exists(stop + '.command'):
                        out['command_lists'] += 1
                    if not timed and counts[i] == 2 and min(counts) == 2:
                        ready(stop)
        except BaseException as e:
            with guard:
                out.setdefault('error', []).append('reader %d: %r' % (i, e))
                ready(stop)
    many = [threading.Thread(target=loop, args=(i,)) for i in range(arg['threads'])]
    [t.start() for t in many]
    [t.join() for t in many]
    out['seen_churn'] = sorted(seen_churn)
    return out


def role_churn(d, stop, arg):
    """Create, delete and rename files in D between the start and stop signals."""
    rng, live, did = random.Random(arg['seed']), [], {'create': 0, 'delete': 0, 'rename': 0, 'command_ops': 0}
    first, made = None, set()
    await_start(stop)
    did['interval'] = [None, None]
    while not os.path.exists(stop):
        grow = rng.random() < (0.7 if len(live) < arg['most'] // 2 else 0.3)
        for _ in range(rng.randrange(1, 60)):
            try:
                if grow or not live:
                    n = churnname(rng)
                    touch(os.path.join(d, n))
                    made.add(n)
                    live.append(n)
                    operation = 'create'
                elif rng.random() < 0.3:
                    i, n = rng.randrange(len(live)), churnname(rng)
                    os.rename(os.path.join(d, live[i]), os.path.join(d, n))
                    made.add(n)
                    live[i] = n
                    operation = 'rename'
                else:
                    os.unlink(os.path.join(d, live.pop(rng.randrange(len(live)))))
                    operation = 'delete'
                if os.path.exists(stop):
                    break
                record(did['interval'])
                did[operation] += 1
                if os.path.exists(stop + '.command'):
                    did['command_ops'] += 1
            except (OSError, IOError) as e:
                first = first or str(e)
    for n in live:
        os.unlink(os.path.join(d, n))
    did['error'], did['made'] = first, sorted(made)
    return did


def role_delete(d, stop, arg):
    """Delete the churn files of D, one by one, whoever else does."""
    names = [n for n in os.listdir(d) if churned(n)]
    random.Random(arg['seed']).shuffle(names)
    n = 0
    await_start(stop)
    for x in names:
        if os.path.exists(stop):
            break
        try:
            os.unlink(os.path.join(d, x))
            n += 1
            if n == 1:
                touch(stop + '.deleted')
        except OSError as e:
            if e.errno != errno.ENOENT:
                raise
    return {'deleted': n}


class Stuck(BaseException):
    """Stop immediately without entering the affected filesystem again."""


def wait_for_worker(p, seconds, ready_file=None):
    deadline = clock() + seconds
    while p.poll() is None:
        if ready_file and os.path.exists(ready_file):
            return
        if clock() >= deadline:
            raise Stuck('worker did not answer in %d seconds, discard the guest' % seconds)
        time.sleep(0.001 if ready_file else 0.01)


def command(argv, workers):
    with tempfile.TemporaryFile() as err:
        # The child removes the marker when the command exits. A parent-side poll can run late and credit unrelated work.
        script = 'active=$1; shift; : > "$active"; "$@"; rc=$?; rm -f "$active"; exit "$rc"'
        env = dict(os.environ, LC_ALL='C')
        p = subprocess.Popen(['sh', '-c', script, 'sh', workers.stopfile + '.command'] + argv,
                             stderr=err, env=env)
        workers.begin()
        if argv[0] == 'find':
            marker = workers.stopfile + '.deleted'
            wait_for_worker(p, 1200, marker)
            workers.overlap = os.path.exists(marker) and p.poll() is None
        wait_for_worker(p, 1200)
        touch(workers.stopfile)
        err.seek(0)
        return p.returncode, err.read().decode('utf-8', 'replace')


def command_problem(name, status, err, left, root=None, known=None):
    """Only a disappearing path during cp/find is expected while another process deletes it."""
    if name in ('cp', 'find'):
        # Admit only a whole-line report about a churn file known to exist
        # directly in the command's tree. Other paths and messages fail.
        if MAC:
            patterns = [r"%s: (?P<path>/[^:\n]+): No such file or directory\Z" % name]
            if name == 'find' and status == 0:
                patterns.append(r"find: -delete: unlink\((?P<path>/[^)\n]+)\): No such file or directory\Z")
        else:
            patterns = ([r"cp: cannot stat '(?P<path>/[^'\n]+)': No such file or directory\Z"]
                        if name == 'cp' else
                        [r"find: '(?P<path>/[^'\n]+)': No such file or directory\Z",
                         r"find: cannot delete '(?P<path>/[^'\n]+)': No such file or directory\Z"])
        lines = err.splitlines()
        unexpected = []
        for line in lines:
            match = next((m for m in (re.match(pattern, line) for pattern in patterns) if m), None)
            if not (match and root and known is not None and
                    os.path.dirname(match.group('path')) == root and
                    churned(os.path.basename(match.group('path'))) and
                    os.path.basename(match.group('path')) in known):
                unexpected.append(line)
        # BSD find can report a concurrent -delete unlink race with exit 0.
        bsd_delete = (MAC and name == 'find' and status == 0 and err and not unexpected and
                      all(line.startswith('find: -delete: unlink(') for line in lines))
        if status not in (0, 1) or (status == 1 and (not err.strip() or unexpected)):
            return '%s exited %d: %r' % (name, status, err)
        if status == 0 and err and not bsd_delete:
            return '%s reported: %r' % (name, err)
    elif status or err:
        return '%s exited %d: %r' % (name, status, err)
    if name == 'find' and left:
        return 'find left %d entries, first %s' % (len(left), left[0])
    return ''


class Others(object):
    """Other programs at work in a folder; stop() ends them and returns what each has to say."""
    def __init__(self):
        self.tmp = tempfile.mkdtemp(prefix='listing.')
        self.stopfile, self.kids = os.path.join(self.tmp, 'stop'), []

    def start(self, role, d, **arg):
        """Start a program, and wait until it is at work."""
        stop = self.stopfile
        f = os.path.join(self.tmp, 'arg%d' % len(self.kids))
        with open(f, 'w') as h:
            json.dump(arg, h)
        output = tempfile.TemporaryFile()
        p = subprocess.Popen([sys.executable, os.path.abspath(__file__), '--role', role, d, stop, f], stdout=output)
        self.kids.append((role, p, output))
        wait_for_worker(p, 180, '%s.ready%d' % (stop, p.pid))

    def begin(self):
        touch(self.stopfile + '.start')

    def stop(self):
        said = {}
        touch(self.stopfile)
        for role, p, output in self.kids:
            wait_for_worker(p, 300)
            output.seek(0)
            out = output.read()
            output.close()
            said.setdefault(role, []).append(json.loads(out.decode()) if p.returncode == 0 else {'died': p.returncode})
        shutil.rmtree(self.tmp)
        for deletion in said.get('delete', []):
            deletion['overlap'] = self.overlap
        return said


def worker_error(said, listers, each, churners, deleters=0, command=False):
    readers, changers = said.get('list', []), said.get('churn', [])
    if len(readers) != listers or len(changers) != churners or len(said.get('delete', [])) != deleters:
        return 'missing workers'
    for role in said:
        for worker in said[role]:
            if 'died' in worker or worker.get('error'):
                return '%s failed: %r' % (role, worker)
    made = set(n for changer in changers for n in changer.get('made', []))
    for reader in readers:
        unknown = set(reader.get('seen_churn', [])) - made - set(reader.get('known_churn', []))
        if unknown:
            return 'listed a churn name never made: %s' % sorted(unknown)[0]
    if command and not any(reader.get('command_lists', 0) for reader in readers):
        return 'no listing completed while the command ran'
    if command and churners and not any(changer.get('command_ops', 0) for changer in changers):
        return 'no folder change completed while the command ran'
    for deletion in said.get('delete', []):
        if not deletion.get('deleted') or not deletion.get('overlap'):
            return 'no deletion observed during find'
    intervals = []
    for reader in readers:
        counts = reader.get('threads', [])
        if reader.get('bad') or len(counts) != each or min(counts) < 2:
            return 'reader: %r' % reader
        if len(reader.get('intervals', [])) != each:
            return 'no reader times'
        intervals.extend(reader['intervals'])
    for changer in changers:
        if not changer.get('interval'):
            return 'no changer times'
        intervals.append(changer['interval'])
        if any(changer.get(k, 0) < 20 for k in ('create', 'delete', 'rename')):
            return 'too few changes: %r' % changer
    if intervals and max(t[0] for t in intervals) >= min(t[1] for t in intervals):
        return 'workers did not overlap: %r' % intervals
    return ''


class Checks(object):
    def __init__(self, opt):
        self.o, self.n, self.bad = opt, 0, 0
        self.opener = Shared if opt['one-handle'] else Stream
        self.d = os.path.join(opt['dir'], 'big')
        self.keep = [keepname(i) for i in range(opt['files'])]

    def ok(self, why, name):
        """WHY is what went wrong, '' or None if nothing did."""
        self.n += 1
        self.bad += bool(why)
        label = self.o['label'] + ': ' if self.o['label'] else ''
        print('%sok %d - %s%s' % ('not ' if why else '', self.n, label, name))
        if why:
            print('#   %s' % why)
        sys.stdout.flush()

    def note(self, what):
        print('# ' + what)

    def big(self):
        if not os.path.isdir(self.d):
            fill(self.d, self.keep)

    def scratch(self, name, count, churn):
        """A folder of COUNT untouched files with CHURN others made before, between and after them."""
        d, rng = os.path.join(self.o['dir'], name), random.Random(7)
        keep = [keepname(i) for i in range(count)]
        both = keep + [churnname(rng) for _ in range(churn)]
        rng.shuffle(both)
        fill(d, both)
        return d, keep, [n for n in both if churned(n)]

    def change(self, d, old, new):
        """Another program deletes OLD and makes NEW; then a second opener lists the folder to its end."""
        for n in old:
            os.unlink(os.path.join(d, n))
        fill(d, new)
        return whole(self.opener, d)

    # ---- one lister

    def sizes(self):
        d, why, have = os.path.join(self.o['dir'], 'sizes'), '', []
        os.mkdir(d)
        for i in range(400):
            why = why or wrong(whole(self.opener, d), have) or wrong(os.listdir(d), have, dots=False)
            if why:
                why = 'with %d files: %s' % (i, why)
                break
            have.append(keepname(i))
            touch(os.path.join(d, have[-1]))
        self.ok(why, 'a folder growing from 0 to 400 files is listed whole at each size')
        shutil.rmtree(d)

    def types(self):
        d = os.path.join(self.o['dir'], 'types')
        os.mkdir(d)
        touch(os.path.join(d, 'file'))
        os.mkdir(os.path.join(d, 'folder'))
        s, got = self.opener(d), {}
        while True:
            e = s.read()
            if e is None:
                break
            got[e[0]] = e[1]
        s.close()
        want = {'file': stat.S_IFREG >> 12, 'folder': stat.S_IFDIR >> 12, '.': stat.S_IFDIR >> 12, '..': stat.S_IFDIR >> 12}
        # platform: a filesystem may say 0, "not known", and the reader then asks the file itself
        self.ok('' if set(got) == set(want) and all(got[k] in (0, want[k]) for k in want) else repr(got), 'each entry has its type')
        shutil.rmtree(d)

    # ---- several, while the folder changes

    def changing(self):
        self.big()
        for churners in (0, 2):
            o = Others()
            each = 2 if self.o['one-handle'] else 1
            for k in range(self.o['listers']):
                o.start('list', self.d, keep=self.keep, one=self.o['one-handle'], threads=each, k=k, timed=True, changing=bool(churners))
            for c in range(churners):
                o.start('churn', self.d, seed=self.o['seed'] + c, most=self.o['files'] // 4)
            o.begin()
            time.sleep(self.o['seconds'] if churners else self.o['seconds'] / 4.0)
            said = o.stop()
            lists = sum(s.get('lists', 0) for s in said['list'])
            bad = sum(s.get('bad', 0) for s in said['list'])
            did = dict((k, sum(s.get(k, 0) for s in said.get('churn', []))) for k in ('create', 'delete', 'rename'))
            why = worker_error(said, self.o['listers'], each, churners)
            self.ok(why, '%d programs list %d files%s: every listing is right' % (
                self.o['listers'], len(self.keep), ' while 2 create, delete and rename others' if churners else ''))
            self.note('%d listings, %d wrong; %s' % (lists, bad, ', '.join('%s %d' % i for i in sorted(did.items()))))

    # ---- by turns, so that every run is the same

    def pause(self):
        for part, where in ((0.1, 'near its start'), (0.5, 'halfway'), (0.95, 'near its end')):
            d, keep, churn = self.scratch('pause', 1500, 1500)
            s = self.opener(d)
            got = rest(s, int(3000 * part))
            late = [latecomer(i) for i in range(300)]
            second = self.change(d, churn[:1200], late)
            got += rest(s)
            s.close()
            self.ok(wrong(got, keep, changing=True) or wrong(second, keep + churn[1200:] + late),
                    'a lister that pauses %s while the folder changes and is listed' % where)
            shutil.rmtree(d)

    def two(self):
        d, keep, churn = self.scratch('two', 1500, 1200)
        a, b = self.opener(d), None
        got, most, ended = ([], []), (170, 230), [False, False]
        rng, turn = random.Random(3), 0
        while not all(ended):
            turn += 1
            if turn == 4:
                b = self.opener(d)
            for k, s in enumerate((a, b)):
                if s and not ended[k]:
                    more = rest(s, most[k])
                    got[k].extend(more)
                    ended[k] = len(more) < most[k]
            for _ in range(40):
                if churn:
                    os.unlink(os.path.join(d, churn.pop(rng.randrange(len(churn)))))
            touch(os.path.join(d, latecomer(turn)))
        a.close()
        b.close()
        self.ok(wrong(got[0], keep, changing=True) or wrong(got[1], keep, changing=True), 'two openers in one program, reading by turns')
        shutil.rmtree(d)

    def rewind(self):
        d, keep, churn = self.scratch('rewind', 700, 300)
        s = self.opener(d)
        why = wrong(rest(s), keep + churn)
        why = why or ('more after the end' if s.read() else '')
        self.ok(why, 'a listing read to its end')
        for n in churn:
            os.unlink(os.path.join(d, n))
        touch(os.path.join(d, latecomer(1)))
        s.rewind()
        again = rest(s)
        self.ok(wrong(again, keep + [latecomer(1)]), 'rewinddir: the same handle lists the folder again')
        self.ok('' if latecomer(1) in again else 'the new file is not shown', 'rewinddir: with a file made since')
        self.ok('' if not set(churn) & set(again) else 'files deleted since are shown', 'rewinddir: without the files deleted since')
        s.close()
        shutil.rmtree(d)

    def seekchanged(self):
        self.seek(True)

    def seek(self, changing=False):
        d, keep, churn = self.scratch('seek', 1500, 900)
        s, marks, got = self.opener(d), [], []
        while True:
            if len(got) % 211 == 0:
                marks.append((len(got), s.tell()))
            e = s.read()
            if e is None:
                break
            got.append(e[0])
        why = wrong(got, keep + churn)
        if changing:
            late = [latecomer(i) for i in range(200)]
            why = why or wrong(self.change(d, churn, late), keep + late)
        for at, where in reversed(marks):
            s.seek(where)
            before = set(got[:at])
            more = rest(s)
            expected = [n for n in keep + ['.', '..'] if n not in before] if changing else got[at:]
            why = why or wrong(more, expected, dots=False, changing=changing)
            if why:
                why = 'from entry %d (position %d): %s' % (at, where, why)
                break
        self.ok(why, 'telldir and seekdir: the rest of the listing from each place kept%s' % (
            ', after the folder changed and was listed' if changing else ''))
        s.close()
        shutil.rmtree(d)

    # ---- the commands people use

    def commands(self):
        copy, rm, find, lists = '', '', '', 0
        for r in range(self.o['rounds']):
            d, keep, initial_churn = self.scratch('cmd%d' % r, 1200, 1200)
            to = os.path.join(self.o['dir'], 'copy%d' % r)

            def others(where, role, known_churn, **arg):
                o = Others()
                for k in range(self.o['listers']):
                    o.start('list', where, keep=keep, one=False, threads=1, k=k, goes=role != 'churn',
                            changing=True, known_churn=known_churn)
                if role:
                    o.start(role, where, seed=r, **arg)
                return o
            o = others(d, 'churn', initial_churn, most=600)
            # a file the changer deletes under cp makes cp complain and go on: what counts is the untouched ones
            cp_status, cp_err = command(['cp', '-R', d, to], o)
            said = o.stop()
            lists += sum(s.get('lists', 0) for s in said['list'])
            copied = os.listdir(to)
            copied_churn = [n for n in copied if churned(n)]
            made = set(initial_churn) | set(n for c in said['churn'] for n in c.get('made', []))
            source_known = sorted(made)
            copy = copy or command_problem('cp', cp_status, cp_err, [], d, made) or wrong(copied, keep, dots=False, changing=True) or \
                ('copied a churn name never made' if set(copied_churn) - made else '') or \
                worker_error(said, self.o['listers'], 1, 1, command=True)
            for gone, role, cmd in ((d, None, ['rm', '-rf', d]), (to, 'delete', ['find', to, '-delete'])):
                o = others(gone, role, source_known if role is None else copied_churn)
                status, err = command(cmd, o)
                said = o.stop()
                lists += sum(s.get('lists', 0) for s in said['list'])
                left = os.listdir(gone) if os.path.isdir(gone) else []
                why = worker_error(said, self.o['listers'], 1, 0, int(role == 'delete'), command=True)
                if cmd[0] == 'rm':
                    why = why or command_problem('rm', status, err, left)
                    if os.path.isdir(gone):
                        why = why or 'rm left the folder in place'
                    rm = rm or why
                else:
                    # find may stop short of the folder itself over a file someone else deleted first
                    find = find or why or command_problem('find', status, err, left, to, copied_churn)
                shutil.rmtree(gone, ignore_errors=True)
        few = '' if lists >= 2 * self.o['rounds'] else 'too little happened: %d listings' % lists
        self.ok(copy or few, 'cp -R of a folder others list and change copies every untouched file')
        self.ok(rm or few, 'rm -rf of a folder others list removes it')
        self.ok(find or few, 'find -delete in a folder others list and delete from leaves no file')

    def run(self):
        if not os.path.isdir(self.o['dir']):
            os.makedirs(self.o['dir'])
        if os.listdir(self.o['dir']):
            usage('%s is not empty' % self.o['dir'])
        for what in self.o['only']:
            try:
                getattr(self, what)()
            except Exception:
                self.ok(traceback.format_exc().strip().replace('\n', '\n#   '), what + ': ran to its end')
        print('1..%d' % self.n)
        if not self.bad:
            shutil.rmtree(self.d, ignore_errors=True)
        return 1 if self.bad else 0 if self.n else 2


ALL = ['sizes', 'types', 'rewind', 'pause', 'two', 'seek', 'seekchanged', 'changing', 'commands']


def usage(why=None):
    sys.stderr.write(why and 'listing.py: %s\n' % why or __doc__)
    sys.exit(2)


def main(argv):
    guest_only('listing.py')
    if argv[:1] == ['--role']:
        with open(argv[4]) as f:
            arg = json.load(f)
        arg = dict((str(k), v) for k, v in arg.items())
        if 'keep' in arg:
            arg['keep'] = [str(n) for n in arg['keep']]
        print(json.dumps(globals()['role_' + argv[1]](argv[2], argv[3], arg)))
        return 0
    opt = {'label': '', 'seconds': 120, 'files': 4000, 'listers': 3, 'rounds': 4, 'seed': 1, 'one-handle': False, 'only': None}
    while argv and argv[0].startswith('--'):
        k = argv.pop(0)[2:]
        if k not in opt:
            usage()
        if k == 'one-handle':
            opt[k] = True
        else:
            v = argv.pop(0)
            opt[k] = v.split(',') if k == 'only' else v if k == 'label' else int(v)
    opt['only'] = opt['only'] or [x for x in ALL if x not in (('sizes', 'commands') if opt['one-handle'] else ('seekchanged',) if MAC else ())]
    if any(opt[k] <= 0 for k in ('rounds', 'seconds', 'files', 'listers')):
        usage()
    if len(argv) != 1 or set(opt['only']) - set(ALL) or (opt['one-handle'] and MAC):
        usage()
    opt['dir'] = os.path.abspath(argv[0])
    return Checks(opt).run()


if __name__ == '__main__':
    try:
        sys.exit(main(sys.argv[1:]))
    except Stuck as e:
        print('# %s' % e)
        sys.exit(124)
    except Exception:
        traceback.print_exc()
        sys.exit(2)
