#!/usr/bin/python
# platform: macOS-only -- 10.9's python 2.7, copiers and VFS
"""usage: mac-metadata.py [--finder] [--fill] [--show] [--apple=DIR] CONTROL VOLUME TABLE COLUMN

One Mac metadata operation per row, run in CONTROL (a folder on HFS+) and in VOLUME (a folder on the volume under test).
A row passes when VOLUME does what HFS+ does, or exactly what TABLE says of COLUMN, and then only when that is an error
the user sees: a table line that shows none is refused, and so is a line nothing used. A move that deletes its source
without storing all of it fails whatever TABLE says. It needs only the two folders; --finder also drives the login
session's Finder; --fill fills VOLUME (under 512 MB) for
the full-disk rows, whose standard is not HFS+ but that nothing is lost. --show prints every result.
--apple is a folder on Mac OS X's own driver for the same kind of disk (FAT, exFAT), reported for comparison on failures.
TABLE's lines: COLUMN[,COLUMN...] | ROW | RESULT | WHY
"""
import ctypes, errno, hashlib, os, re, shutil, stat, struct, subprocess, sys, tempfile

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


def name_read(p):
    try:
        with open(p, 'rb') as f:
            return f.read()
    except (OSError, IOError) as x:
        return errno.errorcode.get(x.errno, str(x.errno))


def same(p, n, want, opt=0):
    v = attempt(xget, p, n, opt)
    return 'reads back' if v == want else 'gone (ENOATTR)' if v == 'ENOATTR' else v if v.startswith('E') and len(v) < 16 else 'reads back changed'


def row(name, when=None):
    def add(fn):
        ROWS.append((name, fn, when))
        return fn
    return add


# E5 item 19: 10.9 HFS+ and mounted-volume outputs are UNVERIFIED until the guest runs.
# Keep both spellings in one fresh directory, and report every lookup and the exclusive
# create. A second name that reads as the first but then silently changes its bytes is red.
@row('NFC and NFD name pair')
def _(d, s):
    composed, decomposed = 'caf\xc3\xa9', 'cafe\xcc\x81'
    first, second = d + '/' + composed, d + '/' + decomposed
    write(first, 'original')
    before = name_read(second)

    def exclusive_second():
        fd = os.open(second, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        try:
            os.write(fd, 'second')
        finally:
            os.close(fd)

    created = attempt(exclusive_second)
    names = sorted('NFC' if n == composed else 'NFD' if n == decomposed else 'other' for n in os.listdir(d))
    return 'alternate before %s, exclusive %s, composed after %s, decomposed after %s, names %s' % (
        before, created, name_read(first), name_read(second), ','.join(names))


# E5 item 19: compare case lookup, exclusive creation, bytes and exact listed names.
# Local 10.9.5 HFS+ control was measured; CI guest and mounted-volume output remain UNVERIFIED.
@row('ASCII case-variant name pair')
def _(d, s):
    first, second = d + '/CaseFile', d + '/casefile'
    write(first, 'original')
    before = name_read(second)

    def exclusive_second():
        fd = os.open(second, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        try:
            os.write(fd, 'second')
        finally:
            os.close(fd)

    created = attempt(exclusive_second)
    return 'alternate before %s, exclusive %s, original after %s, variant after %s, names %r' % (
        before, created, name_read(first), name_read(second), sorted(os.listdir(d)))


# attributes, one call at a time

def xattr_row(size):
    @row('xattr of %d bytes' % size)
    def r(d, s):
        f = d + '/f'
        write(f)
        v = body(size)
        return '%s, %s, listed %s' % (attempt(xset, f, 'user.k', v), same(f, 'user.k', v), attempt(xlist, f))


for _n in (1, 3000, 4096, 60000, 65536, 100000, 1 << 20):
    xattr_row(_n)


@row('32 xattrs on one file, then remove half')
def _(d, s):
    f = d + '/f'
    write(f)
    values = [('user.many.%02d' % i, body(32, i)) for i in xrange(32)]
    sets = [(n, attempt(xset, f, n, v)) for n, v in values]
    reads = sum(attempt(xget, f, n) == v for n, v in values)
    first_list = attempt(xlist, f)
    first_names = set(first_list) if isinstance(first_list, list) else set()
    removals = [(n, attempt(xrm, f, n)) for i, (n, v) in enumerate(values) if i % 2]
    kept = values[::2]
    gone = sum(attempt(xget, f, n) == 'ENOATTR' for i, (n, v) in enumerate(values) if i % 2)
    retained = sum(attempt(xget, f, n) == v for n, v in kept)
    last_list = attempt(xlist, f)
    last_names = set(last_list) if isinstance(last_list, list) else set()
    errors = [a for n, a in sets + removals if a != 'ok']
    errors += [a for a in (first_list, last_list) if isinstance(a, str)]
    expected = set(n for n, v in values)
    remaining = set(n for n, v in kept)
    return 'set %d/32, read %d/32, listed %d/32 extra %d, removed %d/16, gone %d/16, retained %d/16, listed %d/16 extra %d%s' % (
        sum(a == 'ok' for n, a in sets), reads, len(first_names & expected), len(first_names - expected),
        sum(a == 'ok' for n, a in removals), gone, retained, len(last_names & remaining), len(last_names - remaining),
        ', errors %s' % ', '.join(errors) if errors else '')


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


def tiny_row(n):
    @row('fork of %d bytes' % n)
    def r(d, s):
        f, v = d + '/f', body(n)
        write(f)
        a = attempt(xset, f, FORK, v)
        got = attempt(xget, f, FORK)
        return '%s, %s' % (a, 'reads back' if got == v else 'none there' if got == 'ENOATTR' else 'reads back with zeros after it, %d bytes' % len(got)
                           if got[:n] == v and not got[n:].strip('\0') else 'reads back changed')


for _n in (0, 1, 2, 285, 286):
    tiny_row(_n)


# spec: patches/lkl/0046 -- the fork is ._NAME's, two bytes longer than the name: 254 and 255 bytes have no room for it. E is a
#       letter and its accent, three bytes to the Mac and two on the disk
E = 'e\xcc\x81'
LONG = (('253 bytes', 'n' * 253), ('254 bytes', 'n' * 254), ('255 bytes', 'n' * 255), ('253 bytes, accented', E * 84 + 'a'),
        ('254 bytes, accented', E * 84 + 'ab'), ('255 bytes, accented', E * 84 + 'abc'))


def long_row(what, name):
    @row('mv of a forked file with a name of ' + what)
    def r(d, s):
        return copied('mv', s, d, name)

    @row('rename of a forked file to a name of ' + what)
    def n(d, s):
        write(d + '/f')
        for a, v in ((FORK, body(5000)), ('user.k', 'v'), ('big', body(90000))):
            xset(d + '/f', a, v)
        a = attempt(os.rename, d + '/f', d + '/' + name)
        at = [x for x in ('f', name) if os.path.lexists(d + '/' + x)]
        kept = [w for w, a_, v in (('fork', FORK, body(5000)), ('small xattr', 'user.k', 'v'), ('big xattr', 'big', body(90000)))
                if attempt(xget, d + '/' + at[0], a_) == v] if len(at) == 1 else at
        return '%s, named %s, with %s' % (a, 'as before' if at == ['f'] else 'anew', ', '.join(kept) or 'nothing')


for _n in LONG:
    long_row(*_n)


# what may be at ._NAME already: on HFS+ it is any other file

def stale(p, n=400):
    """an AppleDouble file as 10.9 writes one, with a fork of N bytes"""
    h = struct.pack('>II16xHIIIIII', 0x00051607, 0x00020000, 2, 9, 50, 4096 - 50, 2, 4096, n)
    write(p, (h + '\0' * 34 + 'ATTR' + struct.pack('>IIII12xHH', 0, 4096, 156, 0, 0, 0)).ljust(4096, '\0') + body(n, 9))


THERE = (('junk nobody may write', lambda p: (write(p, 'junk, no AppleDouble file'), os.chmod(p, 0o444))), ('an empty file', lambda p: write(p, '')),
         ('a stale AppleDouble file', stale), ('a locked AppleDouble file', lambda p: (stale(p), os.chflags(p, stat.UF_IMMUTABLE))),
         ('a folder', os.mkdir), ('a dangling symlink', lambda p: os.symlink('nowhere', p)))


def there_row(what, put):
    for how in ('mv', 'cp', 'Finder move'):
        @row('%s of a forked file where ._NAME is %s' % (how, what), 'finder' if how != 'mv' and how != 'cp' else None)
        def r(d, s, how=how):
            a = attempt(lambda: put(d + '/._f') and None)
            return copied(how, s, d, kept=KEPT if how == 'mv' else KEPT[:-1]) if a == 'ok' else 'cannot be made: ' + a

    @row('xattr that grows where ._NAME is %s' % what)
    def g(d, s):
        write(d + '/f')
        a = attempt(xset, d + '/f', 'user.k', 'old')
        attempt(lambda: put(d + '/._f') and None)
        b = attempt(xset, d + '/f', 'user.k', body(90000))
        v = attempt(xget, d + '/f', 'user.k')
        return '%s, grown: %s, then %s' % (a, b, {'old': 'the old value', body(90000): 'the new value'}.get(v, 'no value'))


for _w, _p in THERE:
    there_row(_w, _p)


# spec: patches/lkl/0047 -- who hears of an attribute that found no place: every close of the file, for as long as it is open

@row('close() of two files being written, attributes in turn')
def _(d, s):
    fs, out = [os.open(d + '/' + n, os.O_CREAT | os.O_WRONLY) for n in 'fg'], []
    os.mkdir(d + '/._g')
    for i in range(3):
        for n in 'fg':
            out.append(attempt(xset, d + '/' + n, 'big%d' % i, body(90000, i)) == 'ok')
    a = ['%s: set %s, close %s' % (n, 'ok' if all(out[i::2]) else 'refused', attempt(os.close, fs[i])) for i, n in enumerate('fg')]
    return ', '.join(a + ['f has %s' % ('all' if all(attempt(xget, d + '/f', 'big%d' % i) == body(90000, i) for i in range(3)) else 'lost some')])


@row('close() of one file open twice, an attribute refused')
def _(d, s):
    os.close(os.open(d + '/f', os.O_CREAT | os.O_WRONLY))
    a, b = os.open(d + '/f', os.O_WRONLY), os.open(d + '/f', os.O_WRONLY)
    os.mkdir(d + '/._f')
    r = [attempt(xset, d + '/f', 'big', body(90000)), 'the other close ' + attempt(os.close, b), "the setter's close " + attempt(os.close, a)]
    c = os.open(d + '/f', os.O_WRONLY)
    return ', '.join('refused' if x.startswith('E') else x for x in r[:1]) + ', ' + ', '.join(r[1:] + ['opened again, close ' + attempt(os.close, c)])


@row('close() after an attribute was refused and then stored')
def _(d, s):
    a = os.open(d + '/f', os.O_CREAT | os.O_WRONLY)
    os.mkdir(d + '/._f')
    attempt(xset, d + '/f', 'big', body(90000))
    os.rmdir(d + '/._f')
    return 'set %s, close %s' % (attempt(xset, d + '/f', 'big', body(90000, 1)), attempt(os.close, a))


# names that are not the copier's

@row('hard link of a forked file')
def _(d, s):
    write(d + '/f')
    xset(d + '/f', FORK, body(5000))
    xset(d + '/f', 'big', body(90000))
    a = attempt(os.link, d + '/f', d + '/g')
    if a != 'ok':
        return a

    def has(n, want=body(5000)):
        return '%s %s' % (n, 'has both' if attempt(xget, d + '/' + n, FORK) == want and attempt(xget, d + '/' + n, 'big') == body(90000) else 'lost some')
    r = [a, has('g'), attempt(xset, d + '/g', FORK, 'ZZ', 0), 'changed by g: ' + has('f', 'ZZ' + body(5000)[2:]), attempt(os.unlink, d + '/f')]
    return ', '.join(r + ['f gone: ' + has('g', 'ZZ' + body(5000)[2:])])


@row("a hard link's attributes removed by one name")
def _(d, s):
    write(d + '/f')
    xset(d + '/f', FORK, body(5000))
    xset(d + '/f', 'big', body(90000))
    a = attempt(os.link, d + '/f', d + '/g')
    if a != 'ok':
        return a
    return ', '.join([attempt(xget, d + '/g', 'big')[:1] and a, attempt(xrm, d + '/g', FORK), 'f lists %s' % attempt(xlist, d + '/f'),
                      attempt(xrm, d + '/g', 'big'), 'f lists %s' % attempt(xlist, d + '/f')])


@row('hard link of a forked file whose new ._NAME cannot be')
def _(d, s):
    write(d + '/f')
    xset(d + '/f', FORK, body(5000))
    os.mkdir(d + '/._g')
    a = attempt(os.link, d + '/f', d + '/g')
    return '%s, f %s' % (a, 'as before' if attempt(xget, d + '/f', FORK) == body(5000) and os.stat(d + '/f').st_nlink == (2 if a == 'ok' else 1) else 'changed')


@row('fork given to a file with two hard links')
def _(d, s):
    write(d + '/f')
    a = attempt(os.link, d + '/f', d + '/g')
    if a != 'ok':
        return a
    return '%s, by the other name %s' % (attempt(xset, d + '/f', FORK, body(5000)), 'the same' if attempt(xget, d + '/g', FORK) == body(5000) else 'none')


def dot_clean(d, *opts):
    forked(d + '/f', 5000)
    want = have(d + '/f', *KEPT)
    return '%s, %s' % (run(['dot_clean'] + list(opts) + [d], d)[1], 'all kept' if not lacks(d + '/f', want) else 'lost ' + ', '.join(lacks(d + '/f', want)))


@row("a new file where a deleted one's ._NAME was left")
def _(d, s):
    stale(d + '/._f')
    write(d + '/f')
    return 'its fork: %s' % ('none' if attempt(xget, d + '/f', FORK) == 'ENOATTR' else "the deleted file's")


@row("a person's own file named ._NAME")
def _(d, s):
    write(d + '/f')
    write(d + '/._f', 'mine')
    a = attempt(xset, d + '/f', FORK, body(400))
    os.unlink(d + '/f')
    return 'fork: %s, then NAME deleted: it is %s' % ('ok' if a == 'ok' else a if a != 'ENOATTR' else 'refused as if there were none', 'there' if os.path.exists(d + '/._f') else 'gone too')


@row('mv of a folder with attributes where its ._NAME is a folder')
def _(d, s):
    os.mkdir(s + '/f')
    write(s + '/f/in')
    xset(s + '/f', 'big', body(90000))
    os.mkdir(d + '/._f')
    a = run(['mv', s + '/f', d + '/f'], s, d)
    return '%s, source %s, attribute %s' % (a[1], 'kept' if os.path.exists(s + '/f') else 'gone', 'kept' if attempt(xget, d + '/f', 'big') == body(90000) else 'lost')


row('dot_clean of a folder with a forked file')(lambda d, s: dot_clean(d))
row('dot_clean --keep=dotbar of a folder with a forked file')(lambda d, s: dot_clean(d, '--keep=dotbar'))


@row("dot_clean of a ._ file whose attributes the volume has room for")
def _(d, s):
    write(d + '/f')
    a = [attempt(xset, d + '/f', FINFO, FI), attempt(xset, d + '/f', 'user.k', 'v')]
    if os.path.exists(d + '/._f'):
        return 'the volume keeps all in ._ files'
    fi, h = '????abcd' + '\0' * 24, struct.pack('>II16sHIIIIII', 0x00051607, 0x00020000, 'Mac OS X', 2, 9, 50, 3760, 2, 3810, 0)
    write(d + '/._f', (h + fi + '\0\0ATTR' + struct.pack('>IIII12xHHIIHB7s2x', 0, 3810, 140, 3, 0, 1, 140, 3, 0, 7, 'user.k\0') + 'new').ljust(3810, '\0'))
    r = run(['dot_clean', '--keep=dotbar', d], d)[1]
    return '%s, ._ file %s, %s, %s' % (r, 'there' if os.path.exists(d + '/._f') else 'gone', same(d + '/f', FINFO, fi), same(d + '/f', 'user.k', 'new'))


@row('mv of a file with a fork of 2 bytes')
def _(d, s):
    def make(f):
        write(f)
        xset(f, FORK, 'ab')
    return copied('mv', s, d, make=make, kept=('data', 'fork'))


@row('rename of a file without a fork over one with')
def _(d, s):
    write(d + '/f')
    write(d + '/g')
    xset(d + '/g', FORK, body(5000))
    return '%s, fork %s' % (attempt(os.rename, d + '/f', d + '/g'), attempt(xget, d + '/g', FORK)[:7])


@row('xattr on a fifo')
def _(d, s):
    a = attempt(os.mkfifo, d + '/p')
    return 'no fifo: ' + a if a != 'ok' else '%s, %s, %s' % (a, attempt(xset, d + '/p', 'user.k', 'v'), same(d + '/p', 'user.k', 'v'))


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


# platform: 10.9's Finder, asked by a script to move to another disk, copies; NSFileManager and the File Manager then delete the source
MOVE = '''import sys, Foundation
ok, e = Foundation.NSFileManager.defaultManager().moveItemAtPath_toPath_error_(sys.argv[1].decode('utf8'), sys.argv[2].decode('utf8'), None)
sys.exit(0 if ok else 'NSError ' + str(e.code()))'''
FSMOVE = '''import ctypes, os, sys
C = ctypes.CDLL('/System/Library/Frameworks/CoreServices.framework/CoreServices')
r = C.FSPathMoveObjectSync(sys.argv[1], os.path.dirname(sys.argv[2]), None, None, 1)
sys.exit(0 if r == 0 else 'OSStatus %d' % r)'''
COPY += [(n, lambda a, b, code=code: ['/usr/bin/python', '-c', code, a, b]) for n, code in (('NSFileManager move', MOVE), ('File Manager move', FSMOVE))]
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
    if not there and lost:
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

    @row('%s of a file of a group not mine to the volume' % how, when)
    def group(d, s):
        t = tempfile.mkdtemp('', 'mac-metadata-wheel.', '/private/tmp')
        try:
            if os.stat(t).st_gid in os.getgroups() + [os.getegid()]:
                return 'row stopped: /private/tmp gives files a group of mine'
            return copied(how, t, d, make=write, kept=('data',))
        finally:
            shutil.rmtree(t)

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
FULL = 'visible refusal, source kept, no partial destination'


def full_row(how):
    @row('%s of a forked file to a full disk' % how, 'finder fill' if how.startswith('Finder') else 'fill')
    def r(d, s):
        fill(d, 400000)
        r = copied(how, s, d, make=lambda f: forked(f, 3000000))
        return FULL if re.match(r'^exit [1-9][0-9]*, says "[^"]+", source kept, copy: nothing there$', r) else r


for _n in ('mv', 'cp', 'cp -p', 'ditto', 'NSFileManager move', 'File Manager move', 'Finder copy', 'Finder move'):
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


class Attrlist(ctypes.Structure):
    _fields_ = [('count', ctypes.c_uint16), ('reserved', ctypes.c_uint16)] + [(n, ctypes.c_uint32) for n in ('common', 'vol', 'dir', 'file', 'fork')]


@row('creation time set')
def _(d, s):
    f, t = d + '/f', struct.pack('=qq', 1000000000, 0)
    write(f)
    a = attempt(lambda: checked(C.setattrlist(f, ctypes.byref(Attrlist(5, 0, 0x200)), t, len(t), 0)) or None)
    return '%s, %s' % (a, 'kept' if int(os.stat(f).st_birthtime) == 1000000000 else 'not kept')


# E5 item 19: compare the observed fractional timestamp resolution on one file.
# Local 10.9.5 HFS+ was measured; CI guest and mounted volumes remain UNVERIFIED.
@row('fractional atime and mtime')
def _(d, s):
    f = d + '/f'
    write(f)
    changed = attempt(os.utime, f, (1000000000.75, 1000000001.25))
    got = os.stat(f)
    return '%s, atime %.9f, mtime %.9f' % (changed, got.st_atime, got.st_mtime)


# E5 item 19: exercise time_t values just beyond the signed 32-bit limit.
# Local 10.9.5 HFS+ was measured; CI guest and mounted volumes remain UNVERIFIED.
@row('atime and mtime after signed 2038 limit')
def _(d, s):
    f = d + '/f'
    write(f)
    changed = attempt(os.utime, f, (2147483648.125, 2147483649.625))
    got = os.stat(f)
    return '%s, atime %.9f, mtime %.9f' % (changed, got.st_atime, got.st_mtime)


# E5 item 19: exercise 1969 times with fractional seconds on one fresh file.
# Local 10.9.5 HFS+ was measured; CI guest and mounted volumes remain UNVERIFIED.
@row('atime and mtime in 1969')
def _(d, s):
    f = d + '/f'
    write(f)
    changed = attempt(os.utime, f, (-86400.125, -86399.375))
    got = os.stat(f)
    return '%s, atime %.9f, mtime %.9f' % (changed, got.st_atime, got.st_mtime)


# E5 item 19: one time on each side of the signed 64-bit nanosecond boundary.
# Local 10.9.5 HFS+ was measured; CI guest and mounted volumes remain UNVERIFIED.
@row('atime and mtime across 2262 nanosecond limit')
def _(d, s):
    f = d + '/f'
    write(f)
    changed = attempt(os.utime, f, (9223372036.125, 9223372037.625))
    got = os.stat(f)
    return '%s, atime %.9f, mtime %.9f' % (changed, got.st_atime, got.st_mtime)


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


SEEN = re.compile(r'\bE(?!NOATTR)[A-Z]{3,}\b|exit [1-9]|says "[^"]+"')


def table(path, column):
    lines = {}
    for n, l in enumerate(open(path), 1):
        if l.strip() and not l.startswith('#'):
            cols, name, want, why = [x.strip() for x in l.split(' | ')]
            if want.startswith('DESTROYED') or why.startswith('silent: ') or not SEEN.search(want):
                raise SystemExit('%s:%d: an allowed difference must be a visible refusal, never destructive: %s' % (path, n, want))
            if column in cols.split(','):
                lines[name] = want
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
            if when and any('--' + w not in opts for w in when.split()):
                differs.pop(name, None)
                continue
            n += 1
            hfs, got, said = FULL if when and 'fill' in when else result(fn, control, scratch), result(fn, volume, scratch), differs.pop(name, None)
            ok = not got.startswith(('DESTROYED', 'row stopped')) and (got == hfs if said is None else got == said and got != hfs)
            how = '' if said is None or not ok else ' (differs, and says so)'
            failed += not ok
            print('%s %d - %s: %s%s' % ('ok' if ok else 'not ok', n, column, name, how))
            if not ok or '--show' in opts:
                print('#   HFS+:   %s\n#   volume: %s' % (hfs, got) + ('' if said is None or ok else '\n#   table:  %s' % said))
                if not ok and apple:
                    print('#   native: %s' % result(fn, apple[0], scratch))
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
