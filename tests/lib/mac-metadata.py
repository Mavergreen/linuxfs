#!/usr/bin/python
# platform: macOS-only -- 10.9's python 2.7, copiers and VFS
"""usage: mac-metadata.py [--finder] [--fill] [--show] [--apple=DIR] CONTROL VOLUME TABLE COLUMN

One Mac metadata operation per row, run in CONTROL (a folder on HFS+) and in VOLUME (a folder on the volume under test).
A row passes when VOLUME does what HFS+ does, or exactly what TABLE says of COLUMN, and then only when that is an error
the user sees: a table line that shows none is refused unless its WHY begins "silent: " (the maintainer's to allow, and
printed on every run), and so is a line nothing used. A move that deletes its source
without storing all of it fails whatever TABLE says. It needs only the two folders; --finder also drives the login
session's Finder; --fill fills VOLUME (under 512 MB) for
the full-disk rows, whose standard is not HFS+ but that nothing is lost. --show prints every result.
--apple is a folder on Mac OS X's own driver for the same kind of disk (FAT, exFAT), which keeps no modes and says nothing:
doing what that does passes too.
TABLE's lines: COLUMN[,COLUMN...] | ROW | RESULT | WHY
"""
import ctypes, errno, hashlib, os, re, shutil, stat, subprocess, sys, tempfile

C = ctypes.CDLL(None, use_errno=True)
P, Z = ctypes.c_char_p, ctypes.c_size_t
C.setxattr.argtypes = [P, P, P, Z, ctypes.c_uint32, ctypes.c_int]
C.getxattr.argtypes = [P, P, P, Z, ctypes.c_uint32, ctypes.c_int]
C.listxattr.argtypes = [P, P, Z, ctypes.c_int]
C.removexattr.argtypes = [P, P, ctypes.c_int]
C.lchflags.argtypes = [P, ctypes.c_uint32]
C.getxattr.restype = C.listxattr.restype = ctypes.c_ssize_t
NOFOLLOW, CREATE, REPLACE = 1, 2, 4
FORK, FINFO = 'com.apple.ResourceFork', 'com.apple.FinderInfo'
FI = 'TEXTttxt' + '\0' * 24
ROWS = []


class Err(Exception):
    pass


def checked(r):
    if r < 0:
        raise Err(errno.errorcode.get(ctypes.get_errno(), str(ctypes.get_errno())))
    return r


def xset(p, n, v, pos=0, opt=0):
    checked(C.setxattr(p, n, v, len(v), pos, opt))


def xget(p, n, opt=0):
    size = checked(C.getxattr(p, n, None, 0, 0, opt))
    b = ctypes.create_string_buffer(size + 1)
    size = checked(C.getxattr(p, n, b, size, 0, opt))
    return b.raw[:size]


def xrm(p, n):
    checked(C.removexattr(p, n, 0))


def xlist(p, opt=0):
    b = ctypes.create_string_buffer(65536)
    size = checked(C.listxattr(p, b, 65536, opt))
    return sorted(b.raw[:size].split('\0')[:-1])


def body(n, seed=0):
    return ''.join(chr(1 + (i * 7 + i // 251 + seed) % 255) for i in range(n))


def attempt(fn, *a, **k):
    try:
        r = fn(*a, **k)
        return 'ok' if r is None else r
    except Err as x:
        return str(x)
    except (OSError, IOError) as x:
        return errno.errorcode.get(x.errno, str(x))


def write(p, data='data', mode='w'):
    f = open(p, mode)
    f.write(data)
    f.close()


def same(p, n, want, opt=0):
    v = attempt(xget, p, n, opt)
    return 'reads back' if v == want else 'gone (ENOATTR)' if v == 'ENOATTR' else v if v.startswith('E') and len(v) < 16 else 'reads back changed'


def row(name, when=None):
    def add(fn):
        ROWS.append((name, fn, when))
        return fn
    return add


# attributes, one call at a time

def xattr_row(size):
    @row('xattr of %d bytes' % size)
    def r(d, s):
        f = d + '/f'
        write(f)
        v = body(size)
        return '%s, %s, listed %s' % (attempt(xset, f, 'user.k', v), same(f, 'user.k', v), attempt(xlist, f))


for _n in (1, 3000, 60000, 100000, 1 << 20):
    xattr_row(_n)


@row('xattr grown, shrunk and removed')
def _(d, s):
    f, out = d + '/f', []
    write(f)
    for n in (10, 100000, 20):
        out += [attempt(xset, f, 'user.k', body(n, n)), same(f, 'user.k', body(n, n))]
    out += [attempt(xrm, f, 'user.k'), same(f, 'user.k', ''), str(attempt(xlist, f))]
    return ', '.join(out)


@row('xattr CREATE over one, REPLACE of none')
def _(d, s):
    f = d + '/f'
    write(f)
    xset(f, 'user.k', 'v')
    return ', '.join([attempt(xset, f, 'user.k', 'w', 0, CREATE), attempt(xset, f, 'user.j', 'w', 0, REPLACE),
                      attempt(xset, f, 'big', body(90000), 0, CREATE), attempt(xset, f, 'big', 'w', 0, CREATE), same(f, 'user.k', 'v')])


@row('FinderInfo set, listed, zeroed')
def _(d, s):
    f = d + '/f'
    write(f)
    a = attempt(xset, f, FINFO, FI)
    b = '%s, listed %s' % (same(f, FINFO, FI), attempt(xlist, f))
    return ', '.join([a, b, attempt(xset, f, FINFO, '\0' * 32), same(f, FINFO, ''), str(attempt(xlist, f))])


@row('xattr, FinderInfo and big xattr on a folder')
def _(d, s):
    f = d + '/dir'
    os.mkdir(f)
    r = [attempt(xset, f, n, v) + ' ' + same(f, n, v) for n, v in (('user.k', 'v'), (FINFO, '\0' * 8 + '\4' + '\0' * 23), ('big', body(90000)))]
    return ', '.join(r + [str(attempt(xlist, f)), attempt(os.rmdir, f)])


@row('xattr on a symlink itself')
def _(d, s):
    f = d + '/f'
    write(f)
    a = attempt(os.symlink, 'f', d + '/l')
    if a != 'ok':
        return 'no symlink: ' + a
    return ', '.join([attempt(xset, d + '/l', 'user.k', 'v', 0, NOFOLLOW), same(d + '/l', 'user.k', 'v', NOFOLLOW), 'its target lists %s' % attempt(xlist, f)])


# the resource fork, one call at a time

@row('fork set and read by xattr')
def _(d, s):
    f, v = d + '/f', body(300000)
    write(f)
    return '%s, %s, listed %s' % (attempt(xset, f, FORK, v), same(f, FORK, v), attempt(xlist, f))


@row('fork written in the middle')
def _(d, s):
    f, v = d + '/f', body(5000)
    write(f)
    return ', '.join([attempt(xset, f, FORK, v), attempt(xset, f, FORK, 'ZZZZ', 1000), same(f, FORK, v[:1000] + 'ZZZZ' + v[1004:])])


@row('fork by ..namedfork/rsrc')
def _(d, s):
    f, v = d + '/f', body(300000)
    write(f)
    a = attempt(write, f + '/..namedfork/rsrc', v)
    return '%s, %s, %s' % (a, attempt(lambda: 'read' if open(f + '/..namedfork/rsrc').read() == v else 'read changed'), same(f, FORK, v))


@row('fork kept by rename, also over a forked file')
def _(d, s):
    v, out = body(4000), []
    for n in 'fgh':
        write(d + '/' + n)
    out.append(attempt(xset, d + '/f', FORK, v))
    out.append(attempt(xset, d + '/g', FORK, body(5000, 3)))
    out += [attempt(os.rename, d + '/f', d + '/g'), same(d + '/g', FORK, v)]
    out += [attempt(os.rename, d + '/h', d + '/g'), same(d + '/g', FORK, '')]
    os.unlink(d + '/g')
    return ', '.join(out + ['left: %s' % os.listdir(d)])


@row('fork removed')
def _(d, s):
    f = d + '/f'
    write(f)
    return ', '.join([attempt(xset, f, FORK, body(4000)), attempt(xrm, f, FORK), same(f, FORK, ''), str(attempt(xlist, f))])


# spec: patches/lkl/0045 -- the fork is ._NAME's, two bytes longer than the name: 254 and 255 bytes have no room for it
def long_row(n):
    @row('mv of a forked file with a name of %d bytes' % n)
    def r(d, s):
        return copied('mv', s, d, 'n' * n)


for _n in (253, 255):
    long_row(_n)


# copiers

COPY = [
    ('mv', lambda a, b: ['mv', a, b]),
    ('cp', lambda a, b: ['cp', a, b]),
    ('cp -p', lambda a, b: ['cp', '-p', a, b]),
    ('cp -pR', lambda a, b: ['cp', '-pR', a, b]),
    ('ditto', lambda a, b: ['ditto', a, b]),
    ('tar', lambda a, b: ['sh', '-c', 'cd "$1" && /usr/bin/tar cf - "$2" > "$4/.t.tar" && cd "$3" && /usr/bin/tar xpf "$4/.t.tar"', 'sh',
                          os.path.dirname(a), os.path.basename(a), os.path.dirname(b), os.path.dirname(a)]),
    ('rsync -aE', lambda a, b: ['/usr/bin/rsync', '-aE', a, os.path.dirname(b) + '/']),
]
FINDER = '''on run argv
  set src to POSIX file (item 2 of argv) as alias
  set dst to POSIX file (item 3 of argv) as alias
  tell application "Finder"
    with timeout of 60 seconds
      if item 1 of argv is "move" then
        move src to dst
      else
        duplicate src to dst
      end if
    end timeout
  end tell
end run'''


def finder(how):
    def cmd(a, b):
        return ['osascript', '-e', FINDER, how, a, os.path.dirname(b)]
    return cmd


COPY += [('Finder copy', finder('copy')), ('Finder move', finder('move'))]


def run(argv, *dirs):
    p = subprocess.Popen(argv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    said = p.communicate()[0] if not argv[0] == 'osascript' else ''.join(l for l in p.communicate()[0].splitlines(True) if 'rror' in l)
    for i, d in enumerate(dirs):
        said = said.replace(os.path.realpath(d), 'AB'[i]).replace(d, 'AB'[i])
    said = re.sub(r'\.BC\.T_\w+', '.BC.T_*', re.sub(r'n{20,}', 'n*', re.sub(r'(\._?f)\.\w{6}\b', r'\1.*', said)))
    first = said.strip().split('\n')[0]
    return p.returncode, 'exit %d%s' % (p.returncode, ', says "%s"' % first if first else '')


def lacks(f, want):
    """what of WANT the file F lacks"""
    lost = []
    for what, v in want:
        got = attempt(WHAT[what], f)
        if got != v:
            lost.append(what)
    return lost


WHAT = {
    'data': lambda f: hashlib.md5(open(f).read()).hexdigest(),
    'fork': lambda f: hashlib.md5(xget(f, FORK)).hexdigest(),
    'FinderInfo': lambda f: xget(f, FINFO),
    'small xattr': lambda f: xget(f, 'user.small'),
    'big xattr': lambda f: hashlib.md5(xget(f, 'big')).hexdigest(),
    'mode': lambda f: oct(stat.S_IMODE(os.stat(f).st_mode)),
    'mtime': lambda f: int(os.stat(f).st_mtime),
    'flags': lambda f: os.stat(f).st_flags,
}


def have(f, *names):
    return [(n, attempt(WHAT[n], f)) for n in names]


def forked(f, fork=300000):
    write(f, body(2000))
    xset(f, FORK, body(fork))
    xset(f, FINFO, FI)
    xset(f, 'user.small', 'v')
    xset(f, 'big', body(90000))
    os.chmod(f, 0o640)
    os.utime(f, (1000000000, 1000000000))


KEPT = ('data', 'fork', 'FinderInfo', 'small xattr', 'big xattr', 'mode')


def copied(how, s, d, name='f', make=forked, kept=KEPT):
    cmd = dict(COPY)[how]
    a, b = s + '/' + name, d + '/' + name
    make(a)
    want = have(a, *kept)
    rc, said = run(cmd(a, b), s, d)
    there = os.path.lexists(a)
    lost = lacks(b, want) if os.path.lexists(b) else ['everything']
    got = 'all of it' if not lost else 'nothing there' if lost == ['everything'] else 'without ' + ', '.join(lost)
    if not there and set(lost) - set(['mode', 'flags']):
        return 'DESTROYED: %s, source gone, copy: %s' % (said, got)
    return '%s, source %s, copy: %s' % (said, 'kept' if there else 'gone', got)


def copy_rows(how):
    when = 'finder' if how.startswith('Finder') else None
    keep = ('data', 'fork', 'FinderInfo', 'small xattr', 'big xattr') if how in ('cp', 'Finder copy') else KEPT

    @row('%s of a forked file to the volume' % how, when)
    def there(d, s):
        return copied(how, s, d, kept=keep)

    @row('%s of a forked file from the volume' % how, when)
    def back(d, s):
        return copied(how, d, s, kept=keep)

    @row('%s of a file with a small fork, there and back' % how, when)
    def small(d, s):
        os.mkdir(d + '/in')
        os.mkdir(s + '/back')
        there = copied(how, s, d + '/in', make=lambda f: forked(f, 30000), kept=keep)
        return there + '; ' + copied(how, d + '/in', s + '/back', make=lambda f: None, kept=keep)

    @row('%s of a locked file to the volume' % how, when)
    def locked(d, s):
        def make(f):
            write(f)
            os.chflags(f, stat.UF_IMMUTABLE | stat.UF_HIDDEN)
        return copied(how, s, d, make=make, kept=('data', 'flags') if how not in ('cp',) else ('data',))

    @row('%s of a setuid program to the volume' % how, when)
    def setuid(d, s):
        def make(f):
            write(f)
            os.chmod(f, 0o4755)
        return copied(how, s, d, make=make, kept=('data', 'mode') if how != 'cp' else ('data',))


for _n, _c in COPY:
    copy_rows(_n)


def fill(d, leave):
    st = os.statvfs(d)
    if st.f_blocks * st.f_frsize > 512 << 20:
        raise SystemExit('mac-metadata.py: --fill: %s is on a volume over 512 MB' % d)
    write(d + '/room', '\0' * leave)
    n, f = 1 << 20, open(d + '/fill', 'wb', 0)
    while n >= 4096:
        try:
            f.write('\0' * n)
            os.fsync(f.fileno())
        except (IOError, OSError):
            n //= 2
    f.close()
    os.unlink(d + '/room')


# platform: 10.9's mv to a full HFS+ volume exits 0, says nothing and deletes the source, the fork unwritten: not the standard here
# platform: 10.9's ditto goes on past a setxattr that failed with ENOSPC, on HFS+ too (exit 0): its source is all there is to ask of it
FULL = 'refused, source kept'


def full_row(how):
    @row('%s of a forked file to a full disk' % how, 'fill')
    def r(d, s):
        fill(d, 400000)
        r = copied(how, s, d, make=lambda f: forked(f, 3000000))
        return FULL if 'source kept' in r and (how == 'ditto' or not r.startswith('exit 0,')) else r


for _n in ('mv', 'cp', 'ditto'):
    full_row(_n)


# flags

def under_lock(bit, names):
    ops = {
        'write': lambda d: write(d + '/f', 'x', 'r+'), 'append': lambda d: write(d + '/f', 'x', 'a'), 'truncate': lambda d: open(d + '/f', 'w').close(),
        'chmod': lambda d: os.chmod(d + '/f', 0o600), 'xattr': lambda d: xset(d + '/f', 'user.k', 'v'), 'fork': lambda d: xset(d + '/f', FORK, body(300)),
        'xattr -d': lambda d: xrm(d + '/f', 'user.old'), 'utimes': lambda d: os.utime(d + '/f', (1, 1)), 'link': lambda d: os.link(d + '/f', d + '/h'),
        'chown': lambda d: os.chown(d + '/f', os.geteuid(), -1), 'rename over': lambda d: os.rename(d + '/o', d + '/f'),
        'rename': lambda d: os.rename(d + '/f', d + '/g'), 'unlink': lambda d: os.unlink(d + '/f'),
        'make in': lambda d: write(d + '/f/new'), 'mkdir in': lambda d: os.mkdir(d + '/f/dir'), 'unlink in': lambda d: os.unlink(d + '/f/in'),
        'rename out': lambda d: os.rename(d + '/f/in', d + '/out'), 'rmdir': lambda d: os.rmdir(d + '/f'),
        'access': lambda d: None if os.access(d + '/f', os.W_OK) else 'refused', 'read': lambda d: open(d + '/f').close(),
    }

    def r(d, s):
        out = []
        for n in names:
            t = tempfile.mkdtemp('', 'mm.', d)
            write(t + '/o')
            if ' in' in n or n in ('rename out', 'rmdir'):
                os.mkdir(t + '/f')
                write(t + '/f/in') if n != 'rmdir' else None
            else:
                write(t + '/f')
                attempt(xset, t + '/f', 'user.old', 'v')
            a = attempt(os.chflags, t + '/f', bit)
            out.append('%s %s' % (n, attempt(ops[n], t) if a == 'ok' else 'not locked: ' + a))
        return ', '.join(out)
    return r


row('a locked file refuses')(under_lock(2, ['read', 'access', 'write', 'append', 'truncate', 'chmod', 'chown', 'utimes', 'xattr', 'xattr -d', 'fork', 'link',
                                            'rename', 'rename over', 'unlink']))
row('an append-only file refuses')(under_lock(4, ['read', 'write', 'append', 'truncate', 'rename', 'rename over', 'unlink']))
row('a locked folder refuses')(under_lock(2, ['make in', 'mkdir in', 'unlink in', 'rename out', 'rmdir']))


@row('chflags uchg: stored, and it locks')
def _(d, s):
    f = d + '/f'
    write(f)
    r = [attempt(os.chflags, f, stat.UF_IMMUTABLE), 'flags %#x' % os.stat(f).st_flags, 'write ' + attempt(write, f, 'x', 'a'), 'unlink ' + attempt(os.unlink, f)]
    if os.path.exists(f):
        r += ['rename ' + attempt(os.rename, f, d + '/g')]
        g = d + '/g' if os.path.exists(d + '/g') else f
        r += ['chmod ' + attempt(os.chmod, g, 0o600), 'xattr ' + attempt(xset, g, 'user.k', 'v'), 'unlock ' + attempt(os.chflags, g, 0), 'write ' + attempt(write, g, 'x', 'a')]
    return ', '.join(r)


def flag_row(name, bit, on='file'):
    @row('chflags %s on a %s' % (name, on))
    def r(d, s):
        f = d + '/f'
        os.mkdir(f) if on == 'folder' else write(f)
        if on == 'symlink':
            a = attempt(os.symlink, 'f', d + '/l')
            if a != 'ok':
                return 'no symlink: ' + a
            a = attempt(lambda: checked(C.lchflags(d + '/l', bit)) or None)
            r = '%s, flags %#x, its target %#x' % (a, os.lstat(d + '/l').st_flags, os.stat(f).st_flags)
            attempt(lambda: C.lchflags(d + '/l', 0))
            return r
        a = attempt(os.chflags, f, bit)
        r = '%s, flags %#x' % (a, os.stat(f).st_flags)
        return '%s, cleared %s, flags %#x' % (r, attempt(os.chflags, f, 0), os.stat(f).st_flags)


for _n, _b, _o in (('hidden', 0x8000, 'file'), ('hidden', 0x8000, 'folder'), ('uchg', 2, 'folder'), ('uappnd', 4, 'file'), ('nodump', 1, 'file'),
                   ('opaque', 8, 'folder'), ('compressed', 0x20, 'file'), ('schg', 0x20000, 'file'), ('hidden', 0x8000, 'symlink')):
    flag_row(_n, _b, _o)


@row('hidden, the flag and the Finder Info')
def _(d, s):
    f, bit, r = d + '/f', '\0' * 8 + '\x40' + '\0' * 23, []
    write(f)

    def now(what):
        fi = attempt(xget, f, FINFO)
        r.append('%s: flag %s, Finder Info %s' % (what, 'on' if os.stat(f).st_flags & 0x8000 else 'off', 'on' if len(fi) == 32 and ord(fi[8]) & 0x40 else 'off'))
    for what, fn in (('chflags hidden', lambda: os.chflags(f, 0x8000)), ('chflags nohidden', lambda: os.chflags(f, 0)),
                     ('Finder Info set', lambda: xset(f, FINFO, bit)), ('Finder Info cleared', lambda: xset(f, FINFO, FI)),
                     ('Finder Info set again', lambda: xset(f, FINFO, bit)), ('Finder Info removed', lambda: xrm(f, FINFO))):
        a = attempt(fn)
        now(what if a == 'ok' else what + ' ' + a)
    return ', '.join(r)


# ownership and modes

def chown_row(name, uid, gid):
    @row('chown: ' + name)
    def r(d, s):
        f = d + '/f'
        write(f)
        a = attempt(os.chown, f, uid() if callable(uid) else uid, gid() if callable(gid) else gid)
        return '%s, owner %s' % (a, 'mine' if os.stat(f).st_uid in (os.geteuid(), 99) else 'other')


for _r in (('to myself', os.geteuid, -1), ('to myself and my group', os.geteuid, os.getegid), ('to root', 0, -1), ('to another user', 12345, -1),
           ('to a group of mine', -1, lambda: os.getgroups()[-1]), ('to a group not mine', -1, 12345)):
    chown_row(*_r)


def mode_row(m, on='file'):
    @row('chmod %o on a %s' % (m, on))
    def r(d, s):
        f = d + '/f'
        os.mkdir(f) if on == 'folder' else write(f)
        a, got = attempt(os.chmod, f, m), stat.S_IMODE(os.stat(f).st_mode)
        return '%s, mode %s' % (a, 'kept' if got == m else 'kept but for %o' % (m & ~got) if not got & ~m and not m & ~got & ~0o6000 else 'not kept')


for _m, _o in ((0o644, 'file'), (0o444, 'file'), (0o4755, 'file'), (0o2755, 'file'), (0o6711, 'file'), (0o1755, 'file'), (0o700, 'folder'), (0o2775, 'folder'),
               (0o1777, 'folder')):
    mode_row(_m, _o)


@row('ACL')
def _(d, s):
    write(d + '/f')
    return '%s, %s' % (run(['chmod', '+a', 'everyone deny delete', d + '/f'], d)[1],
                       'listed' if 'everyone deny delete' in subprocess.Popen(['ls', '-le', d + '/f'], stdout=subprocess.PIPE).communicate()[0] else 'not listed')


@row('space a file takes: empty, one byte, 8 MiB with a hole')
def _(d, s):
    out = []
    for n in (0, 1, 8 << 20):
        f = open(d + '/f%d' % n, 'w')
        f.truncate(n)
        f.close()
        b = os.stat(d + '/f%d' % n).st_blocks * 512
        out.append('0' if b == 0 else 'as long as it is' if n <= b < n + (1 << 20) else 'less')
    return ', '.join(out)


@row('.DS_Store and ._ files made and listed')
def _(d, s):
    return '%s, %s, %s' % (attempt(write, d + '/.DS_Store'), attempt(write, d + '/._x'), sorted(os.listdir(d)))


def clean(d):
    for top, dirs, files in os.walk(d, topdown=False):
        for n in files + dirs:
            C.lchflags(top + '/' + n, 0)
    subprocess.Popen(['chmod', '-RN', d], stderr=subprocess.PIPE).communicate()
    subprocess.check_call(['rm', '-rf', d])


def result(fn, vol, scratch):
    d, s = tempfile.mkdtemp('', 'mm.', vol), tempfile.mkdtemp('', 'mm.', scratch)
    try:
        return re.sub(r'\bmm\.\w+', 'DIR', fn(d, s))
    except (OSError, IOError, Err) as x:
        return 'row stopped: %s' % (errno.errorcode.get(getattr(x, 'errno', None)) or x)
    finally:
        clean(d)
        clean(s)


SEEN = re.compile(r'\bE[A-Z]{3,}\b|exit [1-9]|says "')


def table(path, column):
    lines = {}
    for n, l in enumerate(open(path), 1):
        if l.strip() and not l.startswith('#'):
            cols, name, want, why = [x.strip() for x in l.split(' | ')]
            if want.startswith('DESTROYED') or bool(SEEN.search(want)) == why.startswith('silent: '):
                raise SystemExit('%s:%d: shows the user no error, and WHY must say "silent: " of that alone: %s' % (path, n, want))
            if column in cols.split(','):
                lines[name] = want
                if why.startswith('silent: '):
                    print('# SILENT DIFFERENCE, %s: %s: %s (%s)' % (column, name, want, why[8:]))
    return lines


def main(argv):
    opts = [a for a in argv if a.startswith('--')]
    control, volume, path, column = [a for a in argv if not a.startswith('--')]
    apple = [a[8:] for a in opts if a.startswith('--apple=')]
    differs, failed, n = table(path, column), 0, 0
    scratch = tempfile.mkdtemp('', 'mac-metadata.', '/private/tmp')
    os.chown(scratch, -1, os.getegid())
    try:
        for name, fn, when in ROWS:
            if when and '--' + when not in opts:
                differs.pop(name, None)
                continue
            n += 1
            hfs, got, said = FULL if when == 'fill' else result(fn, control, scratch), result(fn, volume, scratch), differs.pop(name, None)
            ok = not got.startswith(('DESTROYED', 'row stopped')) and (got == hfs if said is None else got == said and got != hfs)
            how = '' if said is None or not ok else ' (differs, and says so)'
            if not ok and said is None and apple and not got.startswith(('DESTROYED', 'row stopped')) and got == result(fn, apple[0], scratch):
                ok, how = True, " (as Mac OS X's own driver)"
            failed += not ok
            print('%s %d - %s: %s%s' % ('ok' if ok else 'not ok', n, column, name, how))
            if not ok or '--show' in opts:
                print('#   HFS+:   %s\n#   volume: %s' % (hfs, got) + ('' if said is None or ok else '\n#   table:  %s' % said))
            sys.stdout.flush()
    finally:
        shutil.rmtree(scratch)
    for name in sorted(differs):
        failed += 1
        n += 1
        print('not ok %d - %s: the table has a row nothing ran: %s' % (n, column, name))
    print('1..%d' % n)
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
