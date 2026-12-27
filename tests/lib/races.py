#!/usr/bin/env python
# platform: host-agnostic
"""What a program is told about a name that another program removes, moves or replaces at the same moment.

usage: races.py [options] DIR

DIR is a folder on the filesystem under test, empty or absent. Nothing else is needed: no image, no mount command, no
daemon. It runs as a user, under python 2.7 or 3, on macOS and Linux, and prints TAP; exit 1 if any check fails, 2 if it
could not check. Two programs meet at each name in turn: one takes it away, the other makes one call on it. The call may
work, or say the name is not there (ENOENT). It may not say anything else, and of a name that is replaced but never
gone (rename over it), it may not even say that. Of two programs that remove one name, exactly one is told it did. A
pair whose two programs both stop for STUCK seconds fails, and nothing after it is run: they may never end.

On a Mac it runs only in a throwaway guest (LINUXFS_DISPOSABLE_GUEST=1; exit 77 anywhere else). Never set that on a Mac
anyone uses: on 10.9.5, link and unlink of one file on a macFUSE volume at the same moment hung both programs in the
kernel, and whoever looked into that folder after them, until a reboot.

  --label NAME     put before every check's name (default: none)
  --rounds N       names for each pair of calls (default 1500)
  --only NAME,...  some of the pairs, named TAKER-CALL
  --table          print what each call was told, not checks
"""
from __future__ import print_function
import collections, ctypes, errno, json, mmap, os, random, shutil, subprocess, sys, tempfile, time, traceback

FILE_CALLS = ['unlink', 'stat', 'open', 'append', 'create', 'exclusive', 'rename', 'link', 'chmod', 'utime', 'truncate', 'access', 'list']
FOLDER_CALLS = ['rmdir', 'stat', 'listdir', 'rename', 'inside', 'chmod', 'list']
MAC = sys.platform == 'darwin'
STUCK = 60
access = ctypes.CDLL(None, use_errno=True).access
access.argtypes = [ctypes.c_char_p, ctypes.c_int]
PAIRS = (['unlink-' + c for c in FILE_CALLS] + ['move-' + c for c in FILE_CALLS if c != 'exclusive'] +
         ['rmdir-' + c for c in FOLDER_CALLS] + ['replace-' + c for c in ('stat', 'open', 'append', 'access', 'chmod', 'utime', 'list')])


def guest_only(name):
    """On a Mac, only where nothing is lost if the kernel hangs."""
    if MAC and os.environ.get('LINUXFS_DISPOSABLE_GUEST') != '1':
        print('%s: programs that change the same names at once can hang 10.9 in the kernel on a macFUSE volume, until a reboot: on a Mac it '
              'runs only where LINUXFS_DISPOSABLE_GUEST=1 says this one is a throwaway guest -- skipping' % name)
        sys.exit(77)


class Hung(Exception):
    pass


def touch(path, flags=os.O_CREAT | os.O_WRONLY):
    os.close(os.open(path, flags, 0o644))


def call(what, d, n):
    p = os.path.join(d, n)
    if what == 'unlink':
        os.unlink(p)
    elif what == 'rmdir':
        os.rmdir(p)
    elif what == 'stat':
        os.lstat(p)
    elif what == 'open':
        touch(p, os.O_RDONLY)
    elif what == 'append':
        touch(p, os.O_WRONLY | os.O_APPEND)
    elif what == 'create':
        touch(p)
    elif what == 'exclusive':
        touch(p, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
    elif what == 'rename':
        os.rename(p, p + '.to')
    elif what == 'move':
        os.rename(p, p + '.away')
    elif what == 'replace':
        os.rename(p + '.new', p)
    elif what == 'link':
        os.link(p, p + '.link')
    elif what == 'chmod':
        os.chmod(p, 0o700)
    elif what == 'utime':
        os.utime(p, (1000000000, 1000000000))
    elif what == 'truncate':
        with open(p, 'r+') as f:
            f.truncate(0)
    elif what == 'access':
        if access(p.encode() if not isinstance(p, bytes) else p, os.R_OK):
            raise OSError(ctypes.get_errno(), 'access')
    elif what == 'listdir':
        os.listdir(p)
    elif what == 'inside':
        touch(os.path.join(p, 'x'))
    elif what == 'list':
        if n not in os.listdir(d):
            raise OSError(errno.ENOENT, 'list')
        os.lstat(p)
    else:
        raise ValueError(what)


def run(d, what, meet, me, count, seed):
    """Make the call WHAT on each name, meeting the other program (whose number is 1 - ME) before each."""
    with open(meet, 'r+b') as f:
        m = mmap.mmap(f.fileno(), 32)
    rng, said = random.Random(seed), []
    for i in range(count):
        m[me * 16:me * 16 + 8] = ('%08d' % (i + 1)).encode()
        end = time.time() + 60
        while int(m[(1 - me) * 16:(1 - me) * 16 + 8]) < i + 1:
            if time.time() > end:
                raise RuntimeError('the other program never came to name %d' % i)
        for _ in range(rng.randrange(400) if rng.random() < 0.8 else 0):
            pass
        try:
            call(what, d, 'n%d' % i)
            k = 'ok'
        except (OSError, IOError) as e:
            k = errno.errorcode.get(e.errno, str(e.errno))
        said.append(k)
    m[me * 16:me * 16 + 8] = b'99999999'
    print(json.dumps(said))


def pair(top, name, count):
    """What each of the two programs was told: one outcome each per name."""
    taker, what = name.split('-')
    d = os.path.join(top, name)
    os.mkdir(d)
    for i in range(count):
        n = os.path.join(d, 'n%d' % i)
        if taker == 'rmdir':
            os.mkdir(n)
        else:
            touch(n)
        if taker == 'replace':
            touch(n + '.new')
    fd, meet = tempfile.mkstemp()
    os.write(fd, b'00000000' * 4)
    said = [open('%s.%d' % (meet, me), 'w+') for me in (0, 1)]
    kids = [subprocess.Popen([sys.executable, os.path.abspath(__file__), '--run', d, w, meet, str(me), str(count)],
                             stdout=said[me], stderr=subprocess.STDOUT) for me, w in enumerate((taker, what))]
    seen, since = None, time.time()
    while any(k.poll() is None for k in kids):
        os.lseek(fd, 0, 0)
        now = os.read(fd, 32)
        if now != seen:
            seen, since = now, time.time()
        if time.time() - since > STUCK:
            raise Hung('%s: no answer for %d s near name %d; pids %s' % (name, STUCK, min(int(now[:8]), int(now[16:24])), [k.pid for k in kids]))
        time.sleep(0.02)
    os.close(fd)
    out = []
    for f in said:
        f.seek(0)
        out.append(f.read())
        f.close()
        os.unlink(f.name)
    os.unlink(meet)
    if any(k.returncode for k in kids):
        raise RuntimeError('a program died: %s' % ' '.join(out))
    shutil.rmtree(d, ignore_errors=True)
    return [json.loads(o) for o in out]


def wrong(name, count, takers, calls):
    """Why what the two programs were told is not what a filesystem may say, or None."""
    if name not in PAIRS or count <= 0:
        return 'invalid pair or count'
    if any(not isinstance(results, list) or len(results) != count for results in (takers, calls)):
        return 'missing per-name outcomes'
    taker, what = name.split('-')
    allowed = {('ok', 'ok'), ('ok', 'ENOENT')}
    if what in ('unlink', 'rmdir', 'rename'):
        allowed = {('ok', 'ENOENT'), ('ENOENT', 'ok')}
    elif what == 'inside':
        allowed = {('ok', 'ENOENT'), ('ENOTEMPTY', 'ok')}
    elif what == 'exclusive':
        allowed = {('ok', 'ok'), ('ok', 'EEXIST')}
    elif taker == 'replace' or what == 'create':
        allowed = {('ok', 'ok')}
    for i, result in enumerate(zip(takers, calls)):
        if result not in allowed:
            return 'n%d: %s got %s and %s got %s' % (i, taker, result[0], what, result[1])
    return None


def main(argv):
    guest_only('races.py')
    if argv[:1] == ['--run']:
        if len(argv) != 6 or argv[4] not in ('0', '1') or not 0 < int(argv[5]) < 99999999:
            return 2
        run(argv[1], argv[2], argv[3], int(argv[4]), int(argv[5]), int(argv[4]))
        return 0
    o = {'label': '', 'rounds': '1500', 'only': ','.join(PAIRS), 'table': False}
    while argv and argv[0].startswith('--'):
        k = argv.pop(0)[2:]
        if k not in o:
            return 2
        o[k] = True if k == 'table' else argv.pop(0)
    if len(argv) != 1 or not 0 < int(o['rounds']) < 99999999 or set(o['only'].split(',')) - set(PAIRS):
        return 2
    top = os.path.abspath(argv[0])
    if not os.path.isdir(top):
        os.makedirs(top)
    n = bad = 0
    for name in o['only'].split(','):
        try:
            a, b = pair(top, name, int(o['rounds']))
        except Hung as e:
            print('not ok %d - %s%s: both programs are answered' % (n + 1, o['label'] and o['label'] + ': ', name))
            print('#   %s\n1..%d' % (e, n + 1))
            sys.stdout.flush()
            os._exit(1)
        if o['table']:
            print('%-18s taker %-42s call %s' % (name, json.dumps(collections.Counter(a), sort_keys=True), json.dumps(collections.Counter(b), sort_keys=True)))
        else:
            n += 1
            why = wrong(name, int(o['rounds']), a, b)
            print('%sok %d - %s%s: both outcomes agree for each name' % ('not ' if why else '', n, o['label'] and o['label'] + ': ', name))
            if why:
                bad = 1
                print('#   %s (of %s rounds)' % (why, o['rounds']))
        sys.stdout.flush()
    if not o['table']:
        print('1..%d' % n)
    return bad


if __name__ == '__main__':
    try:
        sys.exit(main(sys.argv[1:]))
    except Exception:
        traceback.print_exc()
        sys.exit(2)
