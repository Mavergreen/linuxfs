#!/usr/bin/python
# -*- coding: utf-8 -*-
# platform: host-agnostic -- python 2.7 as Mac OS X 10.9 has it, and python 3
#   usage: fsmodel.py run      [OPTION...] DIR            seeded random operations by several processes, against a model
#          fsmodel.py full     [OPTION...] DIR            fills DIR's volume, works on it while it is full, empties and reuses it
#          fsmodel.py replay   [OPTION...] DIR FILE.ops...   the operations of each file, which must now do what the model says
#          fsmodel.py minimize [OPTION...] DIR FILE.ops NEW.ops   the fewest operations that still fail as FILE.ops does
#          DIR is an empty folder on the volume under test, and all the engine needs of it but a way to remount:
#            --remount CMD    a shell command that unmounts and mounts the volume again (default: no remounts)
#            --fs NAME        what the volume can hold: ext4 btrfs xfs f2fs apfs hfs ntfs exfat vfat (default ext4)
#            --where WORD     said in results and REPLAY lines: which mount path this is
#            --seed N, --seeds FILE, --commit SHA   seeds, a file of them, and one more from a commit's name (each may repeat)
#            --ops N --procs N --remounts N   operations, processes and remounts for each seed (2000, 3, 2)
#            --also CMD       after each seed, CMD with an empty folder on the volume as its last argument must exit 0
#            --out DIR        where a failing seed's operations go, as WHERE-SEED.ops (default: the current folder)
#            --manifest DIR   run/replay: export the checked model tree outside the volume and keep its matching trial folder
#            --seconds N      minimize: stop looking for fewer after so long (600)
#            --renew CMD      minimize: a shell command that makes the volume new and empty, before each trial: for a fault that ruins it
#            --limit N        seconds one operation may take (300); after one that takes longer nothing else is tried on the volume
#            --around FAULT[,FAULT]   leave out what a known fault makes wrong, which a file of tests/regressions/model fails for meanwhile:
#                             fuse-hidden, the .fuse_hidden files of what is deleted while open, and the folders they keep from being
#                             deleted; hard-links, a file's second name; into-itself, a folder moved into one of its own,
#                             or onto one that holds it
#            --plant NAME     a fault of our own, to see it found: rename-copies write-rounds list-drops room-lies xattr-lies
#          Every listing must be the model's, every byte, and every error the one a program is promised. Operations that cannot affect
#          each other run at once; what reads while another writes may see each byte old or new. A failure prints
#            REPLAY: model FS WHERE SEED OPS PROCS
#          On a macFUSE volume of a Mac, more than one process and --also are refused (2) but in a throwaway guest, which
#          LINUXFS_DISPOSABLE_GUEST=1 says: two programs changing the same names there have hung 10.9 in the kernel.
#          TAP on stdout; exit 0 all right, 1 a failure, 2 misuse, 4 a failure after which the volume may answer nothing more.
from __future__ import print_function
import ctypes, errno, getopt, hashlib, json, multiprocessing, os, random, shutil, signal, stat, subprocess, sys, time, unicodedata

MAC = sys.platform == 'darwin'
PY2 = sys.version_info[0] == 2
if PY2:
    text = unicode
else:
    text = str
BIG = 1 << 20
ROOM = 48 << 20
XROOM = 900

# what each can hold. links: hard and symbolic; win: only the names Windows takes; mode: keeps a mode; xattr
CAPS = {}
for _fs in ('ext4', 'btrfs', 'xfs', 'f2fs', 'apfs', 'hfs'):
    CAPS[_fs] = {'links': 1, 'mode': 1, 'xattr': 1, 'win': 0}
CAPS['apfs']['prefix'] = 'osx.'   # platform: linux-apfs-rw's name for the Mac's own xattrs, which have none
CAPS['ntfs'] = {'links': 1, 'mode': 0, 'xattr': 1, 'win': 1}
CAPS['exfat'] = CAPS['vfat'] = {'links': 0, 'mode': 0, 'xattr': 0, 'win': 1}

NAMES = [u'a', u'b', u'c.txt', u'd', u'two words', u'Café', u'한글', u'ガぎぐ.txt', u'日本語', u'\U0001f600 smile', u'.hidden', u"it's",
         u'dots...in.it', u'n' * 200, u'm' * 255, u'語' * 80]
UNIX_NAMES = [u'a"q"b', u'question?', u'star*', u'back\\slash', u'end.', u'end ', u'pipe|', u' lead']
TOO_LONG = u'l' * 300
SIZES = [1, 10, 511, 512, 513, 4095, 4096, 4097, 10000, 65535, 65536, 65537, 100000, 131072, 262145]
MODES = [0o600, 0o644, 0o755, 0o700, 0o640]
DIRMODES = [0o755, 0o700, 0o750]


class Wrong(Exception):
    def __init__(self, kind, message):
        Exception.__init__(self, message)
        self.kind, self.message = kind, message


class Gone(Wrong):
    """A process that did not answer: the volume may never again."""


class Dice(random.Random):
    # platform: from one seed, python 2 and 3 draw the same random(), and different choice() and randrange()
    def randrange(self, a, b=None):
        a, b = (0, a) if b is None else (a, b)
        return a + int(self.random() * (b - a))

    def choice(self, some):
        return some[self.randrange(len(some))]


def data(tag, off, n):
    first, last = off // 16, (off + n + 15) // 16
    head = '%06x ' % (tag & 0xffffff)
    s = ''.join([head + '%08x\n' % (k & 0xffffffff) for k in range(first, last)]).encode('ascii')
    return s[off - first * 16:off - first * 16 + n]


def errname(e):
    n = errno.errorcode.get(e, str(e))
    return {'ENODATA': 'ENOATTR', 'EOPNOTSUPP': 'ENOTSUP', 'ENOTSUPP': 'ENOTSUP'}.get(n, n)


def show(name):
    s = json.dumps(name)
    return s if len(s) < 60 else s[:40] + '...' + s[-12:]


# ---------------------------------------------------------------- what a process does

class Xattr(object):
    def __init__(self, prefix):
        self.prefix = prefix
        if MAC:
            c = ctypes.CDLL(None, use_errno=True)
            self.c = c
            for f in (c.getxattr, c.listxattr):
                f.restype = ctypes.c_ssize_t
            c.setxattr.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_uint32, ctypes.c_int]
            c.getxattr.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_uint32, ctypes.c_int]
            c.listxattr.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_int]
            c.removexattr.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_int]

    def ok(self, r):
        if r < 0:
            e = ctypes.get_errno()
            raise OSError(e, os.strerror(e))
        return r

    def set(self, p, name, value):
        if MAC:
            self.ok(self.c.setxattr(p, name.encode(), value, len(value), 0, 1))
        else:
            os.setxattr(p, self.prefix + name, value, follow_symlinks=False)

    def get(self, p, name):
        if not MAC:
            return os.getxattr(p, self.prefix + name, follow_symlinks=False)
        b = ctypes.create_string_buffer(65536)
        n = self.ok(self.c.getxattr(p, name.encode(), b, 65536, 0, 1))
        return b.raw[:n]

    def list(self, p):
        if not MAC:
            return [n[len(self.prefix):] for n in os.listxattr(p, follow_symlinks=False) if n.startswith(self.prefix + 'model.')]
        b = ctypes.create_string_buffer(65536)
        n = self.ok(self.c.listxattr(p, b, 65536, 1))
        return [s.decode('utf-8') for s in b.raw[:n].split(b'\0') if s.startswith(b'model.')]

    def remove(self, p, name):
        if MAC:
            self.ok(self.c.removexattr(p, name.encode(), 1))
        else:
            os.removexattr(p, self.prefix + name, follow_symlinks=False)


def filler(tag, off, n):
    """Blocks for a file that only has to be big: 4 KiB at a time, each saying which file and block it is."""
    first, last = off // 4096, (off + n + 4095) // 4096
    s = b''.join([(('%015x %015x\n' % (tag, k)).encode('ascii')) * 128 for k in range(first, last)])
    return s[off - first * 4096:off - first * 4096 + n]


class Worker(object):
    def __init__(self, base, plant, prefix):
        self.base, self.plant, self.fds, self.x = base, plant, {}, Xattr(prefix)
        os.umask(0o022)

    def path(self, rel):
        p = self.base + u'/' + rel if rel else self.base
        return p.encode('utf-8')

    def run(self, op):
        try:
            return ('ok', getattr(self, 'do_' + op[0])(*op[1:]))
        except (OSError, IOError) as e:
            return ('err', errname(e.errno))

    def pour(self, fd, d):
        i = 0
        while i < len(d):
            i += os.write(fd, d[i:])

    def drink(self, fd, n):
        out = []
        while n is None or n > 0:
            s = os.read(fd, 1 << 20 if n is None else min(n, 1 << 20))
            if not s:
                break
            out.append(s)
            if n is not None:
                n -= len(s)
        return b''.join(out)

    def at(self, off):
        return off & ~65535 if self.plant == 'write-rounds' else off

    def do_open(self, h, p, flags):
        f = {'r': os.O_RDONLY, 'w': os.O_WRONLY, 'b': os.O_RDWR}[flags[0]]
        for c, v in (('c', os.O_CREAT), ('x', os.O_EXCL), ('t', os.O_TRUNC), ('a', os.O_APPEND)):
            if c in flags:
                f |= v
        self.fds[h] = os.open(self.path(p), f, 0o644)

    def do_write(self, h, off, n, tag):
        os.lseek(self.fds[h], self.at(off), 0)
        self.pour(self.fds[h], data(tag, off, n))

    def do_append(self, h, n, tag):
        self.pour(self.fds[h], data(tag, 0, n))

    def do_read(self, h, off, n):
        os.lseek(self.fds[h], off, 0)
        return self.drink(self.fds[h], n)

    def do_ftrunc(self, h, n):
        os.ftruncate(self.fds[h], n)

    def do_trunc(self, p, n):
        # platform: python 2.7 has no os.truncate
        if PY2:
            c = ctypes.CDLL(None, use_errno=True)
            c.truncate.argtypes = [ctypes.c_char_p, ctypes.c_int64]
            self.x.ok(c.truncate(self.path(p), n))
        else:
            os.truncate(self.path(p), n)

    def do_fsync(self, h):
        os.fsync(self.fds[h])

    def do_close(self, h):
        os.close(self.fds.pop(h))

    def do_closeall(self):
        for h in list(self.fds):
            os.close(self.fds.pop(h))

    def about(self, st):
        return {'kind': {stat.S_IFREG: 'f', stat.S_IFDIR: 'd', stat.S_IFLNK: 'l'}.get(stat.S_IFMT(st.st_mode), '?'), 'size': st.st_size,
                'links': st.st_nlink, 'mode': st.st_mode & 0o777, 'mtime': int(st.st_mtime)}

    def do_fstat(self, h):
        return self.about(os.fstat(self.fds[h]))

    def do_stat(self, p):
        return self.about(os.lstat(self.path(p)))

    def do_list(self, p):
        out = [unicodedata.normalize('NFC', n.decode('utf-8', 'replace')) for n in os.listdir(self.path(p))]
        return out[:-1] if self.plant == 'list-drops' and len(out) > 4 else out

    def do_mkdir(self, p):
        os.mkdir(self.path(p), 0o755)

    def do_rmdir(self, p):
        os.rmdir(self.path(p))

    def do_unlink(self, p):
        os.unlink(self.path(p))

    def do_rename(self, a, b):
        a, b = self.path(a), self.path(b)
        if self.plant == 'rename-copies' and os.path.isfile(a) and not os.path.islink(a) and a != b and not os.path.isdir(b):
            shutil.copyfile(a, b)
            os.unlink(a)
        else:
            os.rename(a, b)

    def do_link(self, a, b):
        os.link(self.path(a), self.path(b))

    def do_symlink(self, target, p):
        os.symlink(target.encode('utf-8'), self.path(p))

    def do_readlink(self, p):
        return unicodedata.normalize('NFC', os.readlink(self.path(p)).decode('utf-8', 'replace'))

    def do_setx(self, p, name, n, tag):
        if self.plant != 'xattr-lies':
            self.x.set(self.path(p), name, data(tag, 0, n))

    def do_getx(self, p, name):
        return self.x.get(self.path(p), name)

    def do_listx(self, p):
        return self.x.list(self.path(p))

    def do_rmx(self, p, name):
        self.x.remove(self.path(p), name)

    def do_utime(self, p, t):
        os.utime(self.path(p), (t, t))

    def do_chmod(self, p, m):
        os.chmod(self.path(p), m)

    def do_slurp(self, p):
        fd = os.open(self.path(p), os.O_RDONLY)
        try:
            return self.drink(fd, None)
        finally:
            os.close(fd)

    def put(self, p, flags, d, sync):
        fd = os.open(p, flags, 0o644)
        try:
            self.pour(fd, d)
            if sync:
                os.fsync(fd)
        except (OSError, IOError):
            os.close(fd)
            raise
        os.close(fd)

    def do_put(self, p, n, tag):
        self.put(self.path(p), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, data(tag, 0, n), False)

    def do_save(self, p, tmp, n, tag):
        p, tmp = self.path(p), self.path(tmp)
        self.put(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, data(tag, 0, n), True)
        os.rename(tmp, p)

    def do_mkmany(self, p, n):
        os.mkdir(self.path(p), 0o755)
        for i in range(n):
            os.close(os.open(self.path(p + u'/%05d' % i), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644))

    def do_rmtree(self, p):
        """As rm -r does it: list, delete what the listing said, and the folder must then go."""
        p = self.path(p)
        for n in os.listdir(p):
            q = p + b'/' + n
            if stat.S_ISDIR(os.lstat(q).st_mode):
                self.do_rmtree(q.decode('utf-8')[len(self.base) + 1:])
            else:
                os.unlink(q)
        os.rmdir(p)

    def do_walk(self, xattrs):
        out, todo = [], [u'']
        while todo:
            d = todo.pop()
            for n in self.do_list(d):
                rel = d + u'/' + n if d else n
                a = self.do_stat(rel)
                if a['kind'] == 'd':
                    todo.append(rel)
                elif a['kind'] == 'l':
                    a['target'] = self.do_readlink(rel)
                elif a['kind'] == 'f':
                    a['sha1'] = hashlib.sha1(self.do_slurp(rel)).hexdigest()
                if xattrs and a['kind'] in 'fd':
                    a['xattrs'] = dict((k, hashlib.sha1(self.do_getx(rel, k)).hexdigest()) for k in self.do_listx(rel))
                out.append((rel, a))
        return out

    # the full volume's own operations: they say how far they came, for each file is right only if what it was told came true
    def do_big(self, p, flags, off, n, tag, sync):
        """Writes filler at off; says (stage that failed or None, error, bytes write accepted)."""
        stage, err, done = None, None, 0
        try:
            fd = os.open(self.path(p), {'new': os.O_WRONLY | os.O_CREAT | os.O_EXCL, 'old': os.O_WRONLY}[flags], 0o644)
        except (OSError, IOError) as e:
            return ('open', errname(e.errno), 0)
        try:
            stage = 'seek'
            os.lseek(fd, off, 0)
            stage = 'write'
            while done < n:
                done += os.write(fd, filler(tag, off + done, min(1 << 20, n - done)))
            stage = 'fsync'
            if sync:
                os.fsync(fd)
            stage = None
        except (OSError, IOError) as e:
            err = errname(e.errno)
        try:
            os.close(fd)
        except (OSError, IOError) as e:
            if err is None:
                stage, err = 'close', errname(e.errno)
        if self.plant == 'room-lies' and err == 'ENOSPC':
            return (None, None, n)
        return (stage, err, done)

    def do_same(self, p, size, parts, loose):
        """Whether a file has its size, and in each part (from, to, tags) one of the tags' filler; tag 0 is zeros. Else says what differs."""
        try:
            fd = os.open(self.path(p), os.O_RDONLY)
        except (OSError, IOError) as e:
            return 'open: ' + errname(e.errno)
        try:
            real = os.fstat(fd).st_size
            if not (size[0] <= real <= size[1]):
                return 'it has %d bytes, not %s' % (real, size[0] if size[0] == size[1] else '%d to %d' % tuple(size))
            for a, b, tags in parts:
                off = a
                while off < min(b, real):
                    n = min(1 << 20, min(b, real) - off)
                    os.lseek(fd, off, 0)
                    got = self.drink(fd, n)
                    wants = [filler(t, off, n) if t else b'\0' * n for t in tags]
                    if got not in wants:
                        for i in range(0, n, 512):
                            if got[i:i + 512] not in [w[i:i + 512] for w in wants]:
                                return 'bytes %d to %d are %r, not %r' % (off + i, off + i + 512, got[i:i + 33], wants[0][i:i + 33])
                    off += n
            return None
        except (OSError, IOError) as e:
            return 'read: ' + errname(e.errno)
        finally:
            os.close(fd)

    def do_sync(self):
        subprocess.call(['sync'])


def serve(conn, base, plant, prefix, others):
    for c in others:
        c.close()
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    os.chdir('/')
    w = Worker(base, plant, prefix)
    while True:
        try:
            op = conn.recv()
        except EOFError:
            break
        if op is None:
            break
        try:
            conn.send(w.run(op))
        except Exception as e:
            conn.send(('broke', '%s: %s' % (type(e).__name__, e)))
    os._exit(0)


class Crew(object):
    def __init__(self, base, procs, opt):
        ctx = multiprocessing.get_context('fork') if hasattr(multiprocessing, 'get_context') else multiprocessing
        self.conns, self.procs, self.limit, self.log = [], [], opt.limit, None
        for _ in range(procs):
            mine, theirs = ctx.Pipe()
            p = ctx.Process(target=serve, args=(theirs, base, opt.plant, CAPS[opt.fs].get('prefix', 'user.'), self.conns + [mine]))
            p.daemon = True
            sys.stdout.flush()
            p.start()
            theirs.close()
            self.conns.append(mine)
            self.procs.append(p)

    def together(self, jobs):
        """Each (process, op) at once; the answers in the same order."""
        for who, op in jobs:
            self.conns[who].send(op)
        out, end = [], time.time() + self.limit
        for who, op in jobs:
            if not self.conns[who].poll(max(0, end - time.time())):
                late = [o for w, o in jobs if w == who or not self.conns[w].poll(0)]
                raise Gone(op[0] + ': no answer', '%s did not end in %d s' % (' and '.join([say(o) for o in late]), self.limit))
            try:
                r = self.conns[who].recv()
            except EOFError:
                raise Gone(op[0] + ': died', 'the process doing %s died' % say(op))
            if r[0] == 'broke':
                raise Wrong(op[0] + ': broke', '%s: %s' % (say(op), r[1]))
            out.append(r)
        if self.log is not None:
            self.log += [[who, op, how, what if not isinstance(what, (bytes, bytearray)) or how == 'err' else len(what)] for (who, op), (how, what) in zip(jobs, out)]
        return out

    def end(self):
        for c, p in zip(self.conns, self.procs):
            try:
                c.send(None)
            except (OSError, IOError):
                pass
        for p in self.procs:
            p.join(5)
            if p.is_alive():
                os.kill(p.pid, signal.SIGKILL)
                p.join(5)


def say(op):
    return '%s(%s)' % (op[0], ', '.join([show(a) if isinstance(a, text) else str(a) for a in op[1:]]))


# ---------------------------------------------------------------- the model

class Node(object):
    count = 0

    def __init__(self, kind):
        Node.count += 1
        self.id, self.kind, self.links, self.mtime, self.xattrs = Node.count, kind, 1, None, {}
        self.mode = 0o755 if kind == 'd' else 0o644
        self.data, self.names, self.target = bytearray(), {}, None


class Plan(object):
    """What an operation must do: the errors it may give (or none), what it changes, and what it touches."""
    def __init__(self):
        self.errors, self.keys, self.apply, self.check, self.temps = set(), [], None, None, ()


class Bad(Exception):
    pass


def meet(a, b):
    """Whether two uses of one thing may run at once. o: looks, and may see either state."""
    if a[0] == 'o' or b[0] == 'o':
        return True
    if a[0] == b[0] == 's':
        return a[2] <= b[1] or b[2] <= a[1]
    return a[0] == b[0] and a[0] in 'ra'


class Model(object):
    def __init__(self, caps, around=None):
        self.root, self.caps, self.handles, self.hiding = Node('d'), caps, {}, set()
        self.hidden_dirs = {}
        self.around, self.one_name = 'fuse-hidden' in (around or ''), 'hard-links' in (around or '')
        self.outward = 'into-itself' in (around or '')

    # -- names
    def walk(self, plan, parts, start=None, follow=False, depth=0):
        """The folder that holds the last part, the last part, and its node or None."""
        d, node, name = start or self.root, start or self.root, None
        for i, name in enumerate(parts):
            if node is None:
                raise Bad('ENOENT')
            if node.kind != 'd':
                raise Bad('ENOTDIR')
            if len(name) > 255:
                raise Bad('ENAMETOOLONG')
            d = node
            plan.keys.append((('n', d.id, name), ('r',)))
            node = d.names.get(name)
            if node is not None and node.kind == 'l' and (follow or i < len(parts) - 1):
                if depth > 30:
                    raise Bad('ELOOP')
                d, name, node = self.walk(plan, node.target.split(u'/'), d, True, depth + 1)
        return d, name, node

    def look(self, plan, p, follow=False):
        return self.walk(plan, p.split(u'/') if p else [], None, follow)

    def paths(self):
        out, todo = [], [(u'', self.root)]
        while todo:
            p, d = todo.pop()
            for n in sorted(d.names):
                q = p + u'/' + n if p else n
                out.append((q, d.names[n]))
                if d.names[n].kind == 'd':
                    todo.append((q, d.names[n]))
        return out

    def below(self, d):
        out = [d]
        for n in d.names.values():
            if n.kind == 'd':
                out += self.below(n)
        return out

    def size(self):
        seen = set()
        return sum(len(n.data) for p, n in self.paths() if not (n.id in seen or seen.add(n.id)))

    # -- plans
    def plan(self, who, op):
        p = Plan()
        try:
            r = getattr(self, 'p_' + op[0])(p, who, *op[1:])
        except Bad as e:
            p.errors.add(e.args[0])
            r = p
        return None if r is None else p

    def use(self, p, key, *how):
        p.keys.append((key, how))

    def entry(self, p, d, name):
        self.use(p, ('n', d.id, name), 'w')
        self.use(p, ('d', d.id), 'a')

    def handle(self, who, h):
        return self.handles.get((who, h))

    def busy(self, node):
        return any(n is node and f[0] != 'r' for n, f in self.handles.values())

    def p_open(self, p, who, h, path, flags):
        if (who, h) in self.handles:
            return None
        try:
            d, name, node = self.look(p, path, 'x' not in flags)
        except Bad as e:
            if 'c' in flags and e.args[0] in ('ENOENT', 'ELOOP'):
                return self.create_through(p, path, e)
            raise
        if node is None:
            if 'c' not in flags:
                raise Bad('ENOENT')
            if self.look(Plan(), path)[2] is not None:
                return None   # (creates what a dangling symbolic link names)
            self.entry(p, d, name)
        elif 'x' in flags:
            raise Bad('EEXIST')
        elif node.kind == 'd':
            if flags[0] == 'r' and 'c' not in flags:
                return None
            raise Bad('EISDIR')
        elif 't' in flags:
            self.use(p, ('c', node.id), 'w')

        def apply():
            n = node
            if n is None:
                n = d.names[name] = Node('f')
            elif 't' in flags and flags[0] != 'r':
                n.data, n.mtime = bytearray(), None
            self.handles[who, h] = (n, flags)
        p.apply = apply
        return p

    def create_through(self, p, path, e):
        raise e

    def p_write(self, p, who, h, off, n, tag):
        got = self.handle(who, h)
        if got is None:
            return None
        node, flags = got
        if 'a' in flags:
            return None
        if flags[0] == 'r':
            raise Bad('EBADF')
        self.use(p, ('c', node.id), 's', off, off + n)

        def apply():
            if len(node.data) < off:
                node.data.extend(b'\0' * (off - len(node.data)))
            node.data[off:off + n] = data(tag, off, n)
            node.mtime = None
        p.apply = apply
        return p

    def p_append(self, p, who, h, n, tag):
        got = self.handle(who, h)
        if got is None or 'a' not in got[1] or got[1][0] == 'r':
            return None
        node = got[0]
        self.use(p, ('c', node.id), 'w')

        def apply():
            node.data.extend(data(tag, 0, n))
            node.mtime = None
        p.apply = apply
        return p

    def content(self, p, node, off, n):
        self.use(p, ('c', node.id), 'o')
        end = None if n is None else off + n
        before = bytes(node.data[off:end])

        def check(got, changed):
            after = bytes(node.data[off:end])
            if got == before or got == after:
                return
            if before != after:
                lo, hi = sorted((len(before), len(after)))
                lo = 0 if ('emptied', node.id) in changed else lo
                if lo <= len(got) <= hi:
                    a, b = bytearray(before.ljust(hi, b'\0')), bytearray(after.ljust(hi, b'\0'))
                    if all(c == x or c == y or (c == 0 and i >= lo) for i, (c, x, y) in enumerate(zip(bytearray(got), a, b))):
                        return
            raise Wrong('contents', differs(got, after, off) + (' (as another process wrote it)' if before != after else ''))
        p.check = check
        return p

    def p_read(self, p, who, h, off, n):
        got = self.handle(who, h)
        if got is None:
            return None
        if got[1][0] == 'w':
            raise Bad('EBADF')
        return self.content(p, got[0], off, n)

    def p_slurp(self, p, who, path):
        node = self.file(p, path)
        return node and self.content(p, node, 0, None)

    def file(self, p, path):
        node = self.look(p, path, True)[2]
        if node is None:
            raise Bad('ENOENT')
        return node if node.kind == 'f' else None

    def cut(self, p, node, n):
        self.use(p, ('c', node.id), 'w')

        def apply():
            if n < len(node.data):
                del node.data[n:]
            else:
                node.data.extend(b'\0' * (n - len(node.data)))
            node.mtime = None
        p.apply = apply
        return p

    def p_ftrunc(self, p, who, h, n):
        got = self.handle(who, h)
        if got is None:
            return None
        if got[1][0] == 'r':
            raise Bad('EINVAL')
        return self.cut(p, got[0], n)

    def p_trunc(self, p, who, path, n):
        node = self.look(p, path, True)[2]
        if node is None:
            raise Bad('ENOENT')
        if node.kind == 'd':
            raise Bad('EISDIR')
        return self.cut(p, node, n)

    def p_fsync(self, p, who, h):
        return p if self.handle(who, h) else None

    def p_close(self, p, who, h):
        if not self.handle(who, h):
            return None
        node = self.handles[who, h][0]
        def apply():
            self.handles.pop((who, h))
            if node.id in self.hidden_dirs and not any(n is node for n, f in self.handles.values()):
                d = self.hidden_dirs.pop(node.id)
                self.hiding.discard(node.id)
                if d not in self.hidden_dirs.values():
                    self.hiding.discard(d)
        p.apply = apply
        return p

    def about(self, p, node):
        self.use(p, ('c', node.id), 'o')
        self.use(p, ('i', node.id), 'o')
        now = lambda: (node.kind, len(node.data), node.links, node.mode, node.mtime)
        before = now()

        def check(got, changed):
            after = now()
            if got['kind'] != after[0]:
                raise Wrong('stat: kind', 'it is of kind %s, not %s' % (got['kind'], after[0]))
            want = [('size', 1, after[0] == 'f'), ('links', 2, after[0] == 'f' and self.caps['links'] and node.id not in self.hiding), ('mode', 3, after[0] != 'l' and self.caps['mode'])]
            for k, i, on in want:
                slack = changed.get(('i', node.id), 0) if k == 'links' else 0   # (one more and one less at once: in either order)
                if on and k == 'size' and ('emptied', node.id) in changed and got[k] <= max(before[i], after[i]):
                    continue
                if on and not (min(before[i], after[i]) - slack <= got[k] <= max(before[i], after[i]) + slack):
                    raise Wrong('stat: ' + k, '%s is %s, not %s' % (k, got[k], after[i]))
            if after[4] is not None and before[4] == after[4] and got['mtime'] != after[4]:
                raise Wrong('stat: mtime', 'it was changed at %s, not %s' % (got['mtime'], after[4]))
        p.check = check
        return p

    def p_fstat(self, p, who, h):
        got = self.handle(who, h)
        return got and self.about(p, got[0])

    def there(self, p, path):
        node = self.look(p, path)[2]
        if node is None:
            raise Bad('ENOENT')
        return node

    def p_stat(self, p, who, path):
        return self.about(p, self.there(p, path))

    def p_list(self, p, who, path):
        node = self.look(p, path, True)[2]
        if node is None:
            raise Bad('ENOENT')
        if node.kind != 'd':
            raise Bad('ENOTDIR')
        self.use(p, ('d', node.id), 'o')
        before = set(node.names)

        def check(got, changed):
            touched = set(k[2] for k in changed if k[0] == 'n' and k[1] == node.id)
            listed(got, (before & set(node.names)) - touched, before | set(node.names) | touched)
        p.check = check
        return p

    def p_mkdir(self, p, who, path):
        d, name, node = self.look(p, path)
        if node is not None:
            raise Bad('EEXIST')
        self.entry(p, d, name)
        p.apply = lambda: d.names.__setitem__(name, Node('d'))
        return p

    def p_rmdir(self, p, who, path):
        d, name, node = self.look(p, path)
        if node is None:
            raise Bad('ENOENT')
        if node.kind != 'd':
            raise Bad('ENOTDIR')
        self.use(p, ('d', node.id), 'w')
        if node.names:
            raise Bad('ENOTEMPTY')
        if self.hides(node):
            return None
        self.entry(p, d, name)
        p.apply = lambda: d.names.pop(name)
        return p

    def drop(self, node, d):
        node.links -= 1
        if self.around and node.links == 0 and any(n is node for n, f in self.handles.values()):
            self.hiding.update((d.id, node.id))
            self.hidden_dirs[node.id] = d.id

    def hides(self, d):
        return any(x.id in self.hiding for x in self.below(d))

    def p_unlink(self, p, who, path):
        d, name, node = self.look(p, path)
        if node is None:
            raise Bad('ENOENT')
        if node.kind == 'd':
            raise Bad('EPERM' if MAC else 'EISDIR')
        self.entry(p, d, name)
        self.use(p, ('i', node.id), 'a')

        def apply():
            d.names.pop(name)
            self.drop(node, d)
        p.apply = apply
        return p

    def p_rename(self, p, who, a, b):
        for path in (a, b):
            try:
                node = self.look(p, path)
                if path == a and node[2] is None:
                    p.errors.add('ENOENT')
            except Bad as e:
                p.errors.add(e.args[0])
        if p.errors:
            return p
        da, na, x = self.look(p, a)
        db, nb, y = self.look(p, b)
        if self.outward and (any(db is n for n in self.below(x)) or (y is not None and y.kind == 'd' and any(da is n for n in self.below(y)))):
            return None
        if x.kind == 'd' and any(db is n for n in self.below(x)):
            if not (da is db and na == nb):
                p.errors.add('EINVAL')
        if y is x and self.around and any(n is x for n, f in self.handles.values()):
            return None
        if y is not None and y is not x:
            if y.kind == 'd':
                self.use(p, ('d', y.id), 'w')
                if x.kind != 'd':
                    p.errors.add('EISDIR')
                elif y.names:
                    p.errors.update(('ENOTEMPTY', 'EEXIST'))   # (POSIX has either; XFS says the second)
                elif self.hides(y):
                    return None
            elif x.kind == 'd':
                p.errors.add('ENOTDIR')
        if p.errors:
            # (a file onto a folder that holds it is refused for either reason)
            if y is not None and y.kind == 'd' and any(da is n for n in self.below(y)):
                p.errors.update(('ENOTEMPTY', 'EEXIST'))
            return p
        self.entry(p, da, na)
        self.entry(p, db, nb)
        self.use(p, ('i', x.id), 'a')
        if y is not None:
            self.use(p, ('i', y.id), 'a')

        def apply():
            if y is x:
                return
            if y is not None:
                self.drop(y, db)
            da.names.pop(na)
            db.names[nb] = x
        p.apply = apply
        return p

    def p_link(self, p, who, a, b):
        x = self.there(p, a)
        d, name, y = self.look(p, b)
        if x.kind == 'l' or self.one_name:
            return None
        if y is not None:
            p.errors.add('EEXIST')
        if x.kind == 'd':
            p.errors.add('EPERM')
        if p.errors:
            return p
        self.entry(p, d, name)
        self.use(p, ('i', x.id), 'a')

        def apply():
            d.names[name] = x
            x.links += 1
        p.apply = apply
        return p

    def p_symlink(self, p, who, target, path):
        d, name, node = self.look(p, path)
        if node is not None:
            raise Bad('EEXIST')
        self.entry(p, d, name)

        def apply():
            n = d.names[name] = Node('l')
            n.target = target
        p.apply = apply
        return p

    def p_readlink(self, p, who, path):
        node = self.there(p, path)
        if node.kind != 'l':
            raise Bad('EINVAL')

        def check(got, changed):
            if got != node.target:
                raise Wrong('readlink', 'it says %s, not %s' % (show(got), show(node.target)))
        p.check = check
        return p

    def p_setx(self, p, who, path, name, n, tag):
        node = self.there(p, path)
        if node.kind == 'l' or sum(len(v) + 40 for k, v in node.xattrs.items() if k != name) + n + 40 > XROOM:
            return None
        self.use(p, ('x', node.id), 'w')
        p.apply = lambda: node.xattrs.__setitem__(name, data(tag, 0, n))
        return p

    def p_getx(self, p, who, path, name):
        node = self.there(p, path)
        if node.kind == 'l':
            return None
        self.use(p, ('x', node.id), 'r')
        if name not in node.xattrs:
            raise Bad('ENOATTR')
        want = node.xattrs[name]

        def check(got, changed):
            if got != want:
                raise Wrong('xattr', differs(got, want, 0))
        p.check = check
        return p

    def p_listx(self, p, who, path):
        node = self.there(p, path)
        if node.kind == 'l':
            return None
        self.use(p, ('x', node.id), 'r')
        want = set(node.xattrs)
        p.check = lambda got, changed: listed(got, want, want, 'xattrs')
        return p

    def p_rmx(self, p, who, path, name):
        node = self.there(p, path)
        if node.kind == 'l':
            return None
        self.use(p, ('x', node.id), 'w')
        if name not in node.xattrs:
            raise Bad('ENOATTR')
        p.apply = lambda: node.xattrs.pop(name)
        return p

    def p_utime(self, p, who, path, t):
        node = self.look(p, path, True)[2]
        if node is None:
            raise Bad('ENOENT')
        self.use(p, ('c', node.id), 'w')
        # (a folder's changes with every name in it; a file's when what a program still has open is written)
        p.apply = lambda: setattr(node, 'mtime', None if node.kind == 'd' or self.busy(node) else t)
        return p

    def p_chmod(self, p, who, path, m):
        node = self.look(p, path, True)[2]
        if node is None:
            raise Bad('ENOENT')
        self.use(p, ('i', node.id), 'w')
        p.apply = lambda: setattr(node, 'mode', m)
        return p

    def p_put(self, p, who, path, n, tag):
        d, name, node = self.look(p, path, True)
        if node is None:
            if self.look(Plan(), path)[2] is not None:
                return None
            self.entry(p, d, name)
        elif node.kind == 'd':
            raise Bad('EISDIR')
        else:
            self.use(p, ('c', node.id), 'w')
            self.use(p, ('emptied', node.id), 'w')

        def apply():
            x = node
            if x is None:
                x = d.names[name] = Node('f')
            x.data, x.mtime = bytearray(data(tag, 0, n)), None
        p.apply = apply
        return p

    def p_save(self, p, who, path, tmp, n, tag):
        try:
            d, name, node = self.look(p, path)
            t = self.look(p, tmp)
        except Bad:
            return None
        if t[2] is not None or (node is not None and node.kind == 'd'):
            return None
        self.entry(p, t[0], t[1])
        self.entry(p, d, name)
        if node is not None:
            self.use(p, ('i', node.id), 'a')

        def apply():
            if node is not None:
                self.drop(node, d)
            x = d.names[name] = Node('f')
            x.data = bytearray(data(tag, 0, n))
        p.apply = apply
        return p

    def p_mkmany(self, p, who, path, n):
        d, name, node = self.look(p, path)
        if node is not None:
            raise Bad('EEXIST')
        self.entry(p, d, name)

        def apply():
            x = d.names[name] = Node('d')
            for i in range(n):
                x.names[u'%05d' % i] = Node('f')
        p.apply = apply
        return p

    def p_rmtree(self, p, who, path):
        d, name, node = self.look(p, path)
        if node is None:
            raise Bad('ENOENT')
        if node.kind != 'd' or self.hides(node):
            return None
        gone = []
        if self.around and any(n is x for n, f in self.handles.values() for y in self.below(node) for x in y.names.values()):
            return None
        for x in self.below(node):
            self.use(p, ('d', x.id), 'w')
            for k, n in x.names.items():
                self.use(p, ('n', x.id, k), 'w')
                if n.kind != 'd':
                    self.use(p, ('i', n.id), 'a')
                    gone.append((n, x))
        self.entry(p, d, name)

        def apply():
            d.names.pop(name)
            for n, x in gone:
                self.drop(n, x)
        p.apply = apply
        return p

    def compare(self, got):
        """The whole tree, as one process walked it."""
        want = dict(self.paths())
        listed([g[0] for g in got], set(want), set(want), 'the whole tree')
        for path, a in got:
            n = want[path]
            try:
                self.about(Plan(), n).check(a, {})
                if n.kind == 'l' and a['target'] != n.target:
                    raise Wrong('readlink', 'it says %s, not %s' % (show(a['target']), show(n.target)))
                if 'xattrs' in a and a['xattrs'] != dict((k, hashlib.sha1(v).hexdigest()) for k, v in n.xattrs.items()):
                    raise Wrong('xattr', 'its xattrs are %s, not %s, or have other contents' % (sorted(a['xattrs']), sorted(n.xattrs)))
                if n.kind == 'f' and a['sha1'] != hashlib.sha1(bytes(n.data)).hexdigest():
                    raise Wrong('contents', None)
            except Wrong as e:
                e.path = path
                raise


def listed(got, must, may, what='the listing'):
    seen, twice = set(), set()
    for n in got:
        (twice if n in seen else seen).add(n)
    for kind, names in (('twice', twice), ('missing', must - seen), ('not there', seen - may)):
        if names:
            raise Wrong('list: ' + kind, '%s has %d names; %d %s: %s' % (what, len(got), len(names), {
                'twice': 'are there twice', 'missing': 'are missing', 'not there': 'should not be there'}[kind], ', '.join([show(n) for n in sorted(names)[:4]])))


def differs(got, want, off):
    if len(got) != len(want) and got[:min(len(got), len(want))] == want[:len(got)]:
        return '%d bytes, not %d' % (len(got), len(want))
    i = next(i for i in range(max(len(got), len(want))) if got[i:i + 1] != want[i:i + 1])
    j = i // 16 * 16
    return 'from byte %d it is %r, not %r (%d bytes, not %d)' % (off + i, got[j:j + 32], want[j:j + 32], len(got), len(want))


# ---------------------------------------------------------------- running operations

class Run(object):
    def __init__(self, opt, base, procs):
        self.opt, self.base, self.procs = opt, base, procs
        folder(base)
        self.model, self.crew = Model(CAPS[opt.fs], opt.around), Crew(base, procs, opt)
        self.waiting, self.keys, self.counts, self.done = [], {}, {}, []

    def do(self, who, op):
        """Plans an operation and lets it wait for others it may run beside."""
        self.done.append([who] + list(op))
        who %= self.procs
        if op[0] in ('walk', 'remount', 'closeall'):
            self.flush()
            return getattr(self, op[0])()
        if any(w == who for w, _, _ in self.waiting):
            self.flush()
        # platform: PATH_MAX is 1024 on 10.9; /Volumes and /private may come before what the caller sees
        if MAC and any(isinstance(a, text) and len(unicodedata.normalize('NFD', self.base + a).encode('utf-8')) > 980 for a in op[1:]):
            return
        plan = self.model.plan(who, op)
        if plan is None:
            return
        if any(not meet(how, h) for key, how in plan.keys for h in self.keys.get(key, ())):
            self.flush()
            plan = self.model.plan(who, op)
            if plan is None:
                return
        for key, how in plan.keys:
            self.keys.setdefault(key, []).append(how)
        self.waiting.append((who, op, plan))
        if len(self.waiting) == self.procs:
            self.flush()

    def flush(self):
        jobs = self.waiting
        if not jobs:
            return
        self.waiting, self.keys = [], {}
        answers = self.crew.together([(w, op) for w, op, _ in jobs])
        for (who, op, plan), (how, what) in zip(jobs, answers):
            self.counts[op[0]] = self.counts.get(op[0], 0) + 1
            if how == 'err' and what not in plan.errors:
                raise Wrong('%s: %s' % (op[0], what), '%s failed: %s, not %s%s' % (say(op), what, ' or '.join(sorted(plan.errors)) or 'done', beside(jobs, op)))
            if how == 'ok' and plan.errors:
                raise Wrong(op[0] + ': no error', '%s was done, not refused with %s%s' % (say(op), ' or '.join(sorted(plan.errors)), beside(jobs, op)))
        changed = {}
        for (_, _, plan), (how, _) in zip(jobs, answers):
            if how == 'ok':
                for key, use in plan.keys:
                    if use[0] in 'wsa':
                        changed[key] = changed.get(key, 0) + 1
        for (who, op, plan), (how, what) in zip(jobs, answers):
            if how == 'ok' and plan.apply:
                plan.apply()
        for (who, op, plan), (how, what) in zip(jobs, answers):
            if how == 'ok' and plan.check:
                try:
                    plan.check(what, changed)
                except Wrong as e:
                    raise Wrong('%s: %s' % (op[0], e.kind), '%s: %s%s' % (say(op), e.message, beside(jobs, op)))

    def walk(self, when='walk'):
        for who, (how, got) in enumerate(self.crew.together([(w, ('walk', self.model.caps['xattr'])) for w in range(self.procs)])):
            if how == 'err':
                raise Wrong('%s: %s' % (when, got), '%s: reading the whole tree failed: %s' % (when, got))
            try:
                self.model.compare(got)
            except Wrong as e:
                path, message = getattr(e, 'path', None), e.message
                if message is None:
                    r = self.crew.together([(who, ('slurp', path))])[0]
                    want = bytes(dict(self.model.paths())[path].data)
                    message = 'read again it is right' if r[1] == want else differs(r[1], want, 0) if r[0] == 'ok' else r[1]
                raise Wrong('%s: %s' % (when, e.kind), '%s: %s%s' % (when, show(path) + ': ' if path else '', message))
            self.counts['trees read'] = self.counts.get('trees read', 0) + 1

    def closeall(self):
        for how, what in self.crew.together([(w, ('closeall',)) for w in range(self.procs)]):
            if how == 'err':
                raise Wrong('close: ' + what, 'closing every file failed: ' + what)
        self.model.handles.clear()
        self.model.hiding.clear()
        self.model.hidden_dirs.clear()

    def remount(self):
        self.closeall()
        self.walk()
        if self.opt.remount:
            remount(self.opt)
            self.model.hiding.clear()
            self.model.hidden_dirs.clear()
            self.walk('remounted')

    def end(self):
        self.crew.end()


def beside(jobs, op):
    others = [say(o) for _, o, _ in jobs if o is not op]
    return '; at the same time: ' + ', '.join(others) if others else ''


def command(cmd, what):
    p = subprocess.Popen(cmd, shell=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    out = p.communicate()[0]
    if p.returncode:
        raise Gone(what, '%s failed (%d): %s' % (what, p.returncode, out.decode('utf-8', 'replace').strip()[-600:]))


def remount(opt):
    command(opt.remount, 'remount')


def make(rng, model, who, i):
    """One operation for process who, chosen from what the model has now."""
    caps = model.caps
    names = NAMES if caps['win'] else NAMES + UNIX_NAMES
    paths = model.paths()
    files = [p for p, n in paths if n.kind == 'f' and p.split(u'/')[0][:4] != u'many']
    dirs = [u''] + [p for p, n in paths if n.kind == 'd' and p.split(u'/')[0][:4] != u'many' and p.count(u'/') < 3]
    many = [p for p, n in paths if n.kind == 'd' and p[:4] == u'many' and u'/' not in p]
    mine = sorted(h for w, h in model.handles if w == who)
    free = [h for h in range(5) if h not in mine]

    def new():
        d = rng.choice(dirs)
        n = rng.choice(names)
        return d + u'/' + n if d else n

    def old(some=None):
        some = some if some is not None else [p for p, n in paths]
        return rng.choice(some) if some and rng.random() < .93 else new() if rng.random() < .9 else u'a/' + TOO_LONG if rng.random() < .3 else new() + u'/x'

    def size_at(node_size):
        n = rng.choice(SIZES) if rng.random() < .8 else rng.randrange(1, 300000)
        off = rng.choice([0, node_size, rng.randrange(0, node_size + 1), rng.randrange(0, node_size + 1) & ~4095, node_size + rng.choice([1, 4096, 70000])])
        return min(off, BIG), n

    roomy = model.size() < ROOM
    r = rng.random()
    if mine and r < .45:
        h = rng.choice(mine)
        node, flags = model.handles[who, h]
        k = rng.random()
        if k < .4 and roomy and flags[0] != 'r':
            off, n = size_at(len(node.data))
            return ('append', h, n, i) if 'a' in flags else ('write', h, off, n, i)
        if k < .7 and flags[0] != 'w':
            return ('read', h) + size_at(len(node.data))
        if k < .78:
            return ('ftrunc', h, min(size_at(len(node.data))[0], BIG))
        if k < .85:
            return ('fsync', h)
        if k < .9:
            return ('fstat', h)
        return ('close', h)
    pick = [(12, 'open'), (6, 'list'), (4, 'stat'), (4, 'slurp'), (5, 'mkdir'), (3, 'rmdir'), (6, 'unlink'), (12, 'rename'), (3, 'trunc'), (4, 'save'),
            (2, 'utime'), (1, 'mkmany'), (1, 'rmtree')]
    if roomy:
        pick.append((5, 'put'))
    if caps['links']:
        pick += [(3, 'link'), (3, 'symlink'), (2, 'readlink')]
    if caps['mode']:
        pick.append((2, 'chmod'))
    if caps['xattr']:
        pick += [(3, 'setx'), (2, 'getx'), (1, 'listx'), (1, 'rmx')]
    k = rng.random() * sum(w for w, _ in pick)
    for w, op in pick:
        k -= w
        if k < 0:
            break
    xname = u'model.%d' % rng.randrange(3)
    if op == 'open':
        if not free:
            return ('close', rng.choice(mine))
        flags = rng.choice(['r', 'r', 'b', 'b', 'w', 'wa', 'ba', 'wc', 'bc', 'bct', 'bcx', 'wca', 'bt'])
        return ('open', free[0], new() if 'c' in flags and rng.random() < .6 else old(files), flags)
    if op == 'list':
        return ('list', rng.choice(dirs + many) if rng.random() < .95 else old())
    if op in ('stat', 'readlink'):
        return (op, old([p for p, n in paths if n.kind == 'l'] if op == 'readlink' else None))
    if op == 'slurp':
        return (op, old(files))
    if op == 'put':
        return (op, old(files) if rng.random() < .5 else new(), rng.choice(SIZES), i)
    if op == 'mkdir':
        return (op, new())
    if op in ('rmdir', 'unlink'):
        return (op, old([p for p, n in paths if (n.kind == 'd') == (op == 'rmdir') and p[:4] != u'many'] if rng.random() < .9 else None))
    if op == 'rename':
        return (op, old([p for p, n in paths if p[:4] != u'many']), old(files) if rng.random() < .4 else new())
    if op == 'trunc':
        return (op, old(files), min(size_at(rng.choice(SIZES))[0], BIG))
    if op == 'save':
        p = old(files)
        d = p.rsplit(u'/', 1)[0] + u'/' if u'/' in p else u''
        return (op, p, d + u'save-%d' % i, rng.choice(SIZES), i)
    if op == 'utime':
        return (op, old(), 1300000000 + 2 * rng.randrange(100000000))
    if op == 'mkmany':
        return (op, u'many%d' % rng.randrange(2), rng.choice([100, 400, 1000]))
    if op == 'rmtree':
        return (op, rng.choice(many + [d for d in dirs if d] or [u'a']))
    if op == 'link':
        return (op, old(files), new())
    if op == 'symlink':
        return (op, rng.choice(names) if rng.random() < .8 else u'nowhere/at all', new())
    if op == 'chmod':
        p = old()
        d = dict(paths).get(p)
        return (op, p, rng.choice(DIRMODES if d is not None and d.kind != 'f' else MODES[:]) if d is None or d.kind != 'l' else 0o755)
    if op == 'setx':
        return (op, old(), xname, rng.choice([0, 1, 100, 300, 700]), i)
    if op == 'listx':
        return (op, old())
    return (op, old(), xname)


def fresh(opt, name):
    base, i = opt.dir + u'/' + name, 1
    while os.path.lexists((base + u'.%d' % i).encode('utf-8')):   # (a failed run's stays, to be looked at)
        i += 1
    return base + u'.%d' % i


def folder(base):
    try:
        os.mkdir(base.encode('utf-8'))
    except (OSError, IOError) as e:
        raise Gone('mkdir: ' + errname(e.errno), 'making its folder failed: ' + errname(e.errno))


def swept(base):
    """Deletes a trial's folder; what cannot go is left, for the next has its own."""
    shutil.rmtree(base.encode('utf-8'), True)


def write_manifest(opt, run):
    """Keep the model's expected bytes separate from the mounted volume to read its image elsewhere."""
    entries = {}
    for path, node in run.model.paths():
        entry = {'kind': node.kind}
        if node.kind == 'f':
            entry.update(size=len(node.data), sha256=hashlib.sha256(bytes(node.data)).hexdigest())
        elif node.kind == 'l':
            entry['target'] = node.target
        entries[path] = entry
    root = os.path.basename(run.base)
    where = opt.where.encode('utf-8') if isinstance(opt.where, text) else opt.where
    name = '%s-%s-%s.json' % (opt.fs, hashlib.sha256(where).hexdigest()[:12], root)
    path = os.path.join(opt.manifest, name)
    tmp = path + '.new'
    record = {'version': 1, 'root': root, 'fs': opt.fs, 'where': opt.where, 'entries': entries}
    try:
        with open(tmp, 'wb') as f:
            f.write(json.dumps(record, sort_keys=True).encode('utf-8'))
        os.rename(tmp, path)
    except (IOError, OSError) as e:
        raise Wrong('manifest', 'exporting the checked model tree failed: %s' % e)


def random_run(opt, seed):
    rng = Dice(seed)
    run = Run(opt, fresh(opt, u's%d' % seed), opt.procs)
    marks = set(opt.ops * (k + 1) // (opt.remounts + 1) for k in range(opt.remounts + 1))
    fault = None
    try:
        for i in range(1, opt.ops + 1):
            who = rng.randrange(opt.procs)
            run.do(who, make(rng, run.model, who, i))
            if i in marks:
                run.do(0, ('remount',))
            elif i % 400 == 0:
                run.do(0, ('walk',))
        if opt.manifest:
            run.remount()
            write_manifest(opt, run)
    except Wrong as e:
        fault = e
    finally:
        run.end()
    if not fault and not opt.manifest:
        swept(run.base)
    return run, fault


def play(opt, name, procs, ops):
    """Runs a list of operations in a folder of its own: how it went wrong, or None."""
    fault = None
    if opt.renew:
        command(opt.renew, 'a new volume')
    run = Run(opt, fresh(opt, name), procs)
    try:
        for op in ops:
            run.do(op[0], tuple(op[1:]))
        run.flush()
        if not ops or ops[-1][1] != 'remount':
            run.remount()
        if opt.manifest:
            write_manifest(opt, run)
    except Wrong as e:
        fault = e
    finally:
        run.end()
        if not opt.manifest and not opt.renew and not isinstance(fault, Gone):
            swept(run.base)
    return fault


def ops_read(path):
    head, ops = None, []
    with open(path, 'rb') as f:
        for line in f.read().decode('utf-8').splitlines():
            if line.startswith(u'#') or not line.strip():
                continue
            v = json.loads(line)
            if head is None:
                head = v
            else:
                ops.append(v)
    return head, ops


def ops_write(path, head, ops, about=()):
    with open(path, 'wb') as f:
        for line in about:
            f.write((u'# ' + line + u'\n').encode('utf-8'))
        f.write((json.dumps(head, sort_keys=True) + '\n').encode('ascii'))
        for op in ops:
            f.write((json.dumps(op) + '\n').encode('ascii'))


def minimize(opt, head, ops):
    procs, kind, count, end = head['procs'], head.get('kind'), [0], time.time() + opt.seconds

    def fails(some, procs):
        for _ in range(opt.tries):
            count[0] += 1
            e = play(opt, u'm%d' % count[0], procs, some)
            if e is not None and (kind is None or e.kind == kind):
                return e
        return None

    first = fails(ops, procs)
    if first is None:
        return None, ops, procs
    kind = first.kind
    ops = [list(o) for o in ops]
    # what came after the operation that failed is not needed
    lo, hi = 0, len(ops)
    while hi - lo > 1 and time.time() < end:
        mid = (lo + hi) // 2
        if fails(ops[:mid], procs):
            hi = mid
        else:
            lo = mid
    ops, n = ops[:hi], 2
    while len(ops) > 1 and time.time() < end:
        size, smaller = max(1, len(ops) // n), False
        i = 0
        while i < len(ops) and time.time() < end:
            less = ops[:i] + ops[i + size:]
            if less and fails(less, procs):
                ops, smaller = less, True
            else:
                i += size
        if size == 1 and not smaller:
            break
        n = min(len(ops), n if smaller else n * 2)
    alone = [[0] + o[1:] for o in ops]
    if procs > 1 and fails(alone, 1):
        ops, procs = alone, 1
    return kind, ops, procs


# ---------------------------------------------------------------- a full volume

class Full(object):
    """files: path -> (size range, parts), as Worker.do_same takes them. An error for want of room is right anywhere; its absence is a promise."""
    def __init__(self, opt):
        self.opt, self.n, self.base = opt, opt.procs, fresh(opt, u'full')
        folder(self.base)
        self.crew, self.files, self.tag, self.refused, self.names = Crew(self.base, self.n, opt), {}, 0, {}, {}
        self.io_refused = 0
        self.crew.log = []

    def each(self, jobs):
        """Jobs by all processes at once, as many as there are processes at a time."""
        out = []
        for i in range(0, len(jobs), self.n):
            part = jobs[i:i + self.n]
            out += self.crew.together(list(enumerate(part)))
        return out

    def must(self, jobs, what):
        for op, (how, r) in zip(jobs, self.each(jobs)):
            if how == 'err':
                raise Wrong('full: %s: %s' % (what, r), '%s: %s failed: %s' % (what, say(op), r))

    def room(self, op, r):
        """Whether an operation was done; the only reason not to be is that there is no room."""
        if r is None:
            return True
        if r != 'ENOSPC':
            raise Wrong('full: %s: %s' % (op[0], r), '%s on a full volume failed: %s, not ENOSPC' % (say(op), r))
        self.refused[op[0]] = self.refused.get(op[0], 0) + 1
        return False

    def next(self):
        self.tag += 1
        return self.tag

    def wrote(self, op, r):
        """What a do_big left: its file's sizes and parts now."""
        _, p, flags, off, n, tag, sync = op
        stage, err, done = r[1]
        self.room(('big',) + op[1:], err)
        if err == 'ENOSPC' and stage in ('write', 'fsync', 'close'):
            self.io_refused += 1
        if stage == 'open':
            return False
        if stage == 'seek':
            if flags == 'new':
                self.files[p] = ([0, 0], [])
            return False
        if flags == 'new':
            old = ([0, 0], [])
        else:
            old = self.files[p]
        if stage == 'write' and done == 0:
            if flags == 'new':
                self.files[p] = old
            return False
        size, parts = [list(old[0]), list(old[1])]
        end = off + n
        if err is None:
            keep, may = end, end
        elif stage == 'write':
            keep, may = off, off + done
        elif stage == 'close' and sync:
            keep, may = end, end
        else:
            keep, may = off, end
        promised = err is None or stage == 'close' and sync
        size = [max(size[0], end) if promised else size[0], max(size[1], may)]
        cut = []
        for a, b, tags in parts:
            if a < off:
                cut.append((a, min(b, off), tags))
            if b > may:
                cut.append((max(a, may), b, tags))
        if keep > off:
            cut.append((off, keep, [tag]))
        if may > keep:
            edges = sorted(set([keep, may] + [x for a, b, _ in parts for x in (a, b) if keep < x < may]))
            for a, b in zip(edges, edges[1:]):
                before = next((tags for x, y, tags in parts if x <= a < y), [0])
                cut.append((a, b, [tag] + [t for t in before if t != tag]))
        cut.sort()
        complete, at = [], 0
        for a, b, tags in cut:
            if a > at:
                complete.append((at, a, [0]))
            complete.append((a, b, tags))
            at = max(at, b)
        if at < size[1]:
            complete.append((at, size[1], [0]))
        self.files[p] = (size, complete)
        return err is None

    def check(self, when):
        jobs = [('same', p, self.files[p][0], self.files[p][1], False) for p in sorted(self.files)]
        for op, (how, r) in zip(jobs, self.each(jobs)):
            if how == 'err' or r is not None:
                raise Wrong('full: %s: contents' % when, '%s: %s, which was written with no error left unsaid: %s' % (when, show(op[1]), r))
        dirs = sorted(self.names)
        for d, (how, r) in zip(dirs, self.each([('list', d) for d in dirs])):
            if how == 'err':
                raise Wrong('full: list: ' + r, '%s: listing %s failed: %s' % (when, show(d), r))
            must = set(k.rsplit(u'/', 1)[1] for k in self.files if k.rsplit(u'/', 1)[0] == d) | self.names[d]
            listed(r, must, must, '%s: %s' % (when, d))

    def fill(self):
        for w in range(self.n):
            for k in range(2):
                self.names[u'p%d%d' % (w, k)] = set()
        self.must([('mkdir', d) for d in sorted(self.names)], 'before it is full')
        for size, most in ((32 << 20, 400), (1 << 20, 100), (100000, 60), (4096, 400), (10, 400)):
            left, i = set(range(self.n)), 0
            while left and i < most:
                jobs = [('big', u'p%d%d/%d-%d' % (w, i % 2, size, i), 'new', 0, size, self.next(), i % 2 == 0) for w in sorted(left)]
                i += 1
                for w, op, r in zip(sorted(left), jobs, self.crew.together(list(zip(sorted(left), jobs)))):
                    if not self.wrote(op, r):
                        left.discard(w)
            if size > 100000 and left:
                raise Wrong('full: too big', 'the volume is too big to fill: %d files of %d bytes went in' % (i * self.n, size))

    def work(self):
        """What programs do on a full volume: each is done, or refused and nothing is lost."""
        whole = sorted(p for p, (size, parts) in self.files.items() if size[0] == size[1] and size[0] >= 100000)
        some = whole[::max(1, len(whole) // 24)][:24]
        jobs = [('big', p, 'old', 4096 * (k % 7), 65536, self.next(), True) for k, p in enumerate(some)]
        jobs += [('big', p, 'old', self.files[p][0][0], 100000, self.next(), k % 2 == 0) for k, p in enumerate(some)]
        for i in range(0, len(jobs), self.n):
            part = jobs[i:i + self.n]
            for op, r in zip(part, self.crew.together(list(enumerate(part)))):
                self.wrote(op, r)
        if CAPS[self.opt.fs]['xattr']:
            jobs = [('setx', p, u'model.%d' % k, 700, k + 1) for p in some for k in range(2)]
            for op, (how, r) in zip(jobs, self.each(jobs)):
                done = self.room(op, r if how == 'err' else None)
                how, got = self.each([('getx', op[1], op[2])])[0]
                want = data(op[4], 0, op[3])
                if (how, got) != ('ok', want) if done else (how, got) != ('err', 'ENOATTR'):
                    raise Wrong('full: xattr', '%s was %s, and then reading it says %r' % (say(op), 'done' if done else 'refused', got if how == 'err' else got[:32]))
        jobs = [('mkdir', d + u'/' + u'%03d' % k + u'n' * 200) for k in range(100) for d in sorted(self.names)]
        for op, (how, r) in zip(jobs, self.each(jobs)):
            if self.room(op, r if how == 'err' else None):
                d, n = op[1].rsplit(u'/', 1)
                self.names[d].add(n)
        # renames: into another folder, and a new version over the old
        todo = sorted(self.files)[::max(1, len(self.files) // 60)][:60]
        jobs = [('rename', p, sorted(self.names)[(k + 1) % len(self.names)] + u'/moved-%d' % k + u'r' * (k * 4)) for k, p in enumerate(todo)]
        for op, (how, r) in zip(jobs, self.each(jobs)):
            if self.room(op, r if how == 'err' else None):
                self.files[op[2]] = self.files.pop(op[1])
        for k, p in enumerate(sorted(p for p in self.files if u'/moved' not in p)[:40]):
            tmp, tag = p.rsplit(u'/', 1)[0] + u'/new-%d' % k, self.next()
            op = ('big', tmp, 'new', 0, 20000, tag, True)
            if self.wrote(op, self.crew.together([(k % self.n, op)])[0]):
                op = ('rename', tmp, p)
                how, r = self.crew.together([(k % self.n, op)])[0]
                if self.room(op, r if how == 'err' else None):
                    self.files[p] = self.files.pop(tmp)

    def empty(self):
        self.must([('unlink', p) for p in sorted(self.files)], 'deleting on a full volume')
        self.files = {}
        self.must([('rmdir', d + u'/' + n) for d in sorted(self.names) for n in sorted(self.names[d])], 'deleting on a full volume')
        for d in self.names:
            self.names[d] = set()

    def remount(self, when):
        if self.opt.remount:
            remount(self.opt)
            self.check(when)

    def run(self):
        self.fill()
        filled = sum(size[0] for size, parts in self.files.values())
        self.check('full')
        self.remount('full, remounted')
        self.work()
        self.check('worked on while full')
        self.remount('worked on while full, remounted')
        if not self.io_refused:
            raise Wrong('full: no I/O ENOSPC', 'open refused for want of room, but no write, fsync or close reported ENOSPC')
        self.empty()
        self.check('emptied')
        self.crew.together([(0, ('sync',))])
        # half of what it held fits again
        i = 0
        while i * self.n * (1 << 20) < filled // 2:
            jobs = [('big', u'p%d%d/again-%d' % (w, i % 2, i), 'new', 0, 1 << 20, self.next(), i % 2 == 0) for w in range(self.n)]
            for op, r in zip(jobs, self.crew.together(list(enumerate(jobs)))):
                if not self.wrote(op, r):
                    raise Wrong('full: no room again', 'emptied of %d MiB, it has no room for %d: %s' % (filled >> 20, i * self.n, r[1]))
            i += 1
        self.check('reused')
        self.remount('reused, remounted')
        return filled


# ---------------------------------------------------------------- the command

class Options(object):
    fs, where, remount, procs, ops, remounts, also, out, seconds, tries, plant, limit, renew, around, manifest = 'ext4', 'here', None, 3, 2000, 2, None, '.', 600, 2, None, 300, None, None, None


class Tap(object):
    def __init__(self):
        self.n, self.bad = 0, 0

    def ok(self, right, what):
        self.n += 1
        self.bad += not right
        s = u'%sok %d - %s\n' % (u'' if right else u'not ', self.n, what)
        s = s.encode('utf-8')
        getattr(sys.stdout, 'buffer', sys.stdout).write(s)
        sys.stdout.flush()


def leave(tap, gone=False):
    print('1..%d' % tap.n)
    sys.stdout.flush()
    # (python would wait at its exit for a process that a dead volume holds)
    os._exit(4 if gone else 1 if tap.bad else 0)


def seeds_in(path):
    with open(path) as f:
        return [int(line.split('#')[0]) for line in f if line.split('#')[0].strip()]


def misuse(why):
    print('fsmodel.py: ' + why, file=sys.stderr)
    sys.exit(2)


def on_macfuse(path):
    if not MAC:
        return False
    path, best, kind = os.path.realpath(path).decode('utf-8') if PY2 else os.path.realpath(path), u'', u''
    path = unicodedata.normalize('NFD', path)
    for line in subprocess.check_output(['mount']).decode('utf-8', 'replace').splitlines():
        at, _, how = line.partition(u' on ')[2].rpartition(u' (')
        at = unicodedata.normalize('NFD', at)
        if len(at) >= len(best) and (path + u'/').startswith(at.rstrip(u'/') + u'/'):
            best, kind = at, how
    return u'fuse' in kind.split(u',')[0]


def main(argv):
    if len(argv) < 2 or argv[1] not in ('run', 'full', 'replay', 'minimize'):
        misuse('run|full|replay|minimize [OPTION...] DIR [FILE.ops...]')
    names = ['remount', 'fs', 'where', 'seed', 'seeds', 'commit', 'ops', 'procs', 'remounts', 'also', 'out', 'seconds', 'tries', 'plant', 'limit', 'renew', 'around', 'manifest']
    try:
        given, args = getopt.getopt(argv[2:], '', [n + '=' for n in names])
    except getopt.GetoptError as e:
        misuse(str(e))
    opt, seeds = Options(), []
    for k, v in given:
        k = k[2:]
        if k == 'seed':
            seeds.append(int(v))
        elif k == 'seeds':
            seeds += seeds_in(v)
        elif k == 'commit':
            seeds.append(int(v[:8], 16))
        else:
            setattr(opt, k, int(v) if k in ('ops', 'procs', 'remounts', 'seconds', 'tries', 'limit') else v)
    if not args or opt.fs not in CAPS or opt.procs < 1 or set(opt.around.split(',') if opt.around else ()) - set(('fuse-hidden', 'hard-links', 'into-itself')):
        misuse('a DIR, and one of ' + ' '.join(sorted(CAPS)))
    opt.dir = args[0].decode('utf-8') if PY2 else args[0]
    if not os.path.isdir(args[0]):
        misuse(args[0] + ' is no folder')
    if opt.manifest:
        if argv[1] not in ('run', 'replay'):
            misuse('--manifest is for run or replay')
        if not opt.remount:
            misuse('--manifest requires a remount command')
        opt.manifest = opt.manifest.decode('utf-8') if PY2 else opt.manifest
        if not os.path.isdir(opt.manifest):
            misuse('--manifest needs an existing output directory')
        volume, output = os.path.realpath(opt.dir), os.path.realpath(opt.manifest)
        if output == volume or output.startswith(volume + os.sep):
            misuse('--manifest output must be outside the volume under test')
        if os.stat(output).st_dev == os.stat(volume).st_dev:
            misuse('--manifest output must be on another filesystem')
    several = max([opt.procs] + [ops_read(f)[0]['procs'] for f in (args[1:] if argv[1] == 'replay' else args[1:2])])
    if (several > 1 or opt.also) and os.environ.get('LINUXFS_DISPOSABLE_GUEST') != '1' and on_macfuse(args[0]):
        misuse('programs that race on a macFUSE volume can hang 10.9 in the kernel: several processes and --also run only where '
               'LINUXFS_DISPOSABLE_GUEST=1 says this Mac is a throwaway guest')
    tap, label = Tap(), u'%s, %s' % (opt.fs, opt.where)
    if argv[1] == 'run':
        for seed in seeds or misuse('run needs a --seed, --seeds or --commit'):
            t = time.time()
            run, fault = random_run(opt, seed)
            some = ', '.join(['%d %s' % (run.counts.get(k, 0), w) for k, w in (('list', 'listings'), ('rename', 'renames'), ('trees read', 'whole trees read'))])
            tap.ok(not fault, u'%s: seed %d, %d operations by %d processes (%s; %d s)%s' % (
                label, seed, len(run.done), opt.procs, some, time.time() - t, u': ' + fault.message if fault else u''))
            if fault:
                f = os.path.join(opt.out, '%s-%d.ops' % (opt.where, seed))
                ops_write(f, {'fs': opt.fs, 'procs': opt.procs, 'seed': seed, 'where': opt.where, 'around': opt.around, 'kind': fault.kind}, run.done, [fault.message])
                print('REPLAY: model %s %s %d %d %d' % (opt.fs, opt.where, seed, opt.ops, opt.procs))
                print('# its operations: %s' % f)
                if isinstance(fault, Gone):
                    return leave(tap, True)
            if opt.also:
                d = fresh(opt, u'also%d' % seed)
                os.mkdir(d.encode('utf-8'))
                sys.stdout.flush()
                rc = subprocess.call(['/bin/sh', '-c', opt.also + ' "$1"', 'sh', d.encode('utf-8')])
                tap.ok(rc == 0, u'%s: seed %d: %s (exit %d)' % (label, seed, opt.also, rc))
                swept(d)
    elif argv[1] == 'full':
        full, t = Full(opt), time.time()
        try:
            filled, fault = full.run(), None
        except Wrong as e:
            fault = e
        finally:
            full.crew.end()
        if fault:
            tap.ok(False, u'%s: a full volume: %s' % (label, fault.message))
            print('REPLAY: model-full %s %s %d' % (opt.fs, opt.where, opt.procs))
            f = os.path.join(opt.out, '%s-full.log' % opt.where)
            with open(f, 'w') as log:
                log.writelines([json.dumps(line) + '\n' for line in full.crew.log])
            print('# its operations, each with its answer: %s' % f)
            if isinstance(fault, Gone):
                return leave(tap, True)
        else:
            tap.ok(True, u'%s: filled (%d MiB), worked on, emptied and reused; refused for want of room: %s (%d s)' % (
                label, filled >> 20, ', '.join(['%d %s' % (n, k) for k, n in sorted(full.refused.items())]), time.time() - t))
            swept(full.base)
    elif argv[1] == 'replay':
        for i, f in enumerate(args[1:]):
            head, ops = ops_read(f)
            opt.around = head.get('around')
            if head.get('needs') and not CAPS[opt.fs][head['needs']]:
                print('# %s is not for %s, which has no %s' % (os.path.basename(f), opt.fs, head['needs']))
                continue
            fault = play(opt, u'r%d' % i, head['procs'], ops)
            tap.ok(not fault, u'%s: %s, %d operations%s' % (label, os.path.basename(f), len(ops), u': ' + fault.message if fault else u''))
            if isinstance(fault, Gone):
                return leave(tap, True)
    else:
        if len(args) != 3:
            misuse('minimize DIR FILE.ops NEW.ops')
        head, ops = ops_read(args[1])
        opt.around = head.get('around')
        kind, less, procs = minimize(opt, head, ops)
        tap.ok(kind is not None, u'%s: %s: %d operations' % (label, args[1], len(ops)) + (u' down to %d, by %d processes: %s' % (len(less), procs, kind) if kind else u' do not fail'))
        if kind:
            ops_write(args[2], dict(head, procs=procs), less, [u'fails with "%s"' % kind])
    return leave(tap)


if __name__ == '__main__':
    try:
        sys.exit(main(sys.argv))
    except Gone as e:
        print('not ok - ' + e.message)
        sys.exit(4)
    except Exception:
        # (1 is a check that failed and has said so)
        import traceback
        traceback.print_exc()
        sys.exit(3)
