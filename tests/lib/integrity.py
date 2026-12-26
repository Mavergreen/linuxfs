#!/usr/bin/python
# platform: host-agnostic -- python 2.7 as Mac OS X 10.9 has it (writes and checks), and python 3 (checks, on Linux)
#   usage: integrity.py base   DIR STATE FS            files for a later `cold`, whole and closed
#          integrity.py warm   DIR STATE FS            every case on files just written: .S fsynced, .N not
#          integrity.py cold   DIR STATE FS            every case on the files `base` left, after a remount (.C)
#          integrity.py thin   DIR STATE FS            deletes what warm's cases made, once it has been checked, for the room
#          integrity.py random DIR STATE FS SEED ROUND OPS [SECONDS]
#                                                      OPS random operations against a model; the same SEED, ROUND and OPS
#                                                      do the same operations; SECONDS stops it early, saying after how many
#          integrity.py durable DIR STATE FS           files fsynced (and saved by rename), for a copy of the live image
#          integrity.py race   DIR STATE FS            a writer and two readers of one file at once
#          integrity.py fill   DIR STATE FS            writes until the disk is full: what fsync accepted must be kept
#          integrity.py check  DIR STATE FS LABEL [--no-mac|--only]
#                                                      every file in STATE's manifest against DIR (--no-mac: not the
#                                                      Mac's own xattrs, which Linux names otherwise; --only: names STATE
#                                                      does not list are no fault)
#          All but check refuse a DIR that is not on a volume of its own (not STATE's) of at most 1 GiB: never a disk in use.
#          Every block written says which file, which operation and which offset it is for, 32 bytes a record, so a wrong
#          byte names the write it came from. STATE/manifest.json holds the operations, never the data: `check` plays them
#          back into a model. Exit 0 all as written, 1 something differs (DIFF lines) or was refused (REFUSED lines), 2 misuse.
from __future__ import print_function
import binascii, ctypes, fcntl, hashlib, json, mmap, os, random, re, shutil, sqlite3, subprocess, sys, tempfile, threading, time

P = 4096
B = 65536
G4 = 4 << 30
SIZE = 5 * B + 777
REC = 32
F_NOCACHE, F_FULLFSYNC = 48, 51
RECORD = re.compile(br'([A-Za-z0-9.]{1,11}) {1,11}(\d{4}) (\d{14})\n')
# spec: tests/lib/integrity.py big -- a file past 4 GiB is made only where it is a few blocks and a hole, never written out whole
HOLES = ('ext4', 'btrfs', 'xfs', 'f2fs', 'apfs')
PLATFORM_FILES = ('.DS_Store',)


def data(tag, gen, off, n):
    first, last = off // REC, (off + n + REC - 1) // REC
    head = '%-11s %04d ' % (tag, gen)
    s = ''.join([head + '%014d\n' % (k * REC) for k in range(first, last)]).encode('ascii')
    return s[off - first * REC:off - first * REC + n]


class Model(object):
    def __init__(self, ops=()):
        self.pages, self.size, self.ops = {}, 0, []
        for op in ops:
            self.play(op)

    def play(self, op):
        self.ops.append(op)
        if op[0] == 'w':
            self.put(op[3], data(op[1], op[2], op[3], op[4]))
        else:
            self.cut(op[1])

    def put(self, off, d):
        i = 0
        while i < len(d):
            pg, at = divmod(off + i, B)
            n = min(B - at, len(d) - i)
            self.pages.setdefault(pg, bytearray(B))[at:at + n] = d[i:i + n]
            i += n
        self.size = max(self.size, off + len(d))

    def cut(self, size):
        for pg in [p for p in self.pages if p * B >= size]:
            del self.pages[pg]
        if size % B and size // B in self.pages:
            self.pages[size // B][size % B:] = bytearray(B - size % B)
        self.size = size

    def get(self, off, n):
        n = max(0, min(n, self.size - off))
        out = bytearray()
        while n > 0:
            pg, at = divmod(off, B)
            k = min(B - at, n)
            out += self.pages[pg][at:at + k] if pg in self.pages else bytearray(k)
            off, n = off + k, n - k
        return bytes(out)

    def ranges(self):
        if self.size <= 5000 * B:
            return [(o, min(16 * B, self.size - o)) for o in range(0, self.size, 16 * B)]
        near = set()
        for pg in self.pages:
            near.update((pg - 1, pg, pg + 1))
        near.update((0, self.size // B))
        return [(p * B, min(B, self.size - p * B)) for p in sorted(near) if 0 <= p * B < self.size]

    def sum(self):
        h = hashlib.sha256()
        for off, n in self.ranges():
            h.update(self.get(off, n))
        return h.hexdigest()


def whose(b, at, off):
    """What the bytes b hold at index at, where b[0] is at file offset off."""
    if at >= len(b):
        return 'nothing (end of file)'
    for m in RECORD.finditer(bytes(b[max(0, at - REC):at + 2 * REC])):
        start = max(0, at - REC) + m.start()
        if start <= at < start + REC:
            meant = int(m.group(3)) + at - start
            says = '%s write %d for offset %d' % (m.group(1).decode(), int(m.group(2)), meant)
            return says if meant == off + at else says + ' (%+d)' % (off + at - meant)
    z = bytes(b[at:at + 64])
    return 'zeros' if z == b'\0' * len(z) else repr(bytes(b[at:at + 24]))


def diffs(want, have, off, most=4):
    """Lines saying where have (at file offset off) is not want."""
    out, i, n = [], 0, max(len(want), len(have))
    while i < n and len(out) < most:
        if want[i:i + 512] == have[i:i + 512]:
            i += 512
            continue
        j = i
        while want[j:j + 1] == have[j:j + 1]:
            j += 1
        k = j
        while k < n and want[k:k + 512] != have[k:k + 512]:
            k += 512
        k = min(k, n)
        out.append('from %d (64 KiB block %d + %d), about %d bytes: want %s; have %s' % (
            off + j, (off + j) // B, (off + j) % B, k - j, whose(want, j, off), whose(have, j, off)))
        i = k
    return out


def pread(fd, off, n):
    os.lseek(fd, off, os.SEEK_SET)
    out = b''
    while len(out) < n:
        d = os.read(fd, n - len(out))
        if not d:
            break
        out += d
    return out


def pwrite(fd, off, d):
    if off is not None:
        os.lseek(fd, off, os.SEEK_SET)
    while d:
        d = d[os.write(fd, d):]


def odd_pieces(size):
    """Pieces starting at odd offsets, last first, that together cover size bytes."""
    cuts, at, steps, i = [0], 0, (4097, 1, 65535, 12289, 61441, 513, 70001), 0
    while at < size:
        at = min(size, at + steps[i % len(steps)])
        cuts.append(at)
        i += 1
    return [(a, b - a) for a, b in zip(cuts, cuts[1:])][::-1]


def compare(path, model, how):
    """Lines saying how path is not model; how: odd (last piece first, odd offsets) or even (whole, in order)."""
    try:
        fd = os.open(path, os.O_RDONLY)
    except OSError as e:
        return ['cannot open it: %s' % e]
    out = []
    try:
        size = os.fstat(fd).st_size
        if size != model.size:
            out.append('size %d, want %d' % (size, model.size))
        for off, n in model.ranges():
            if how == 'odd':
                parts = {}
                for a, k in odd_pieces(n):
                    parts[a] = pread(fd, off + a, k)
                have = b''.join([parts[a] for a in sorted(parts)])
            else:
                have = pread(fd, off, n)
            want = model.get(off, n)
            if have != want:
                out += diffs(want, have, off)
        if pread(fd, model.size, 1):
            out.append('it reads on past its end')
    except (IOError, OSError) as e:
        out.append('reading it failed: %s' % e)
    finally:
        os.close(fd)
    return out[:8]


class State(object):
    def __init__(self, d, state, fs):
        self.d, self.state, self.fs = d, state, fs
        self.file = os.path.join(state, 'manifest.json')
        self.e, self.bad, self.more = {}, 0, []
        if os.path.exists(self.file):
            with open(self.file) as f:
                self.e = json.load(f)

    def save(self):
        for e in self.e.values():
            if e['kind'] == 'model':
                e['sum'] = Model(e['ops']).sum()
        with open(self.file + '.new', 'w') as f:
            json.dump(self.e, f, sort_keys=True)
        os.rename(self.file + '.new', self.file)

    def path(self, name):
        return os.path.join(self.d, name)

    def diff(self, name, lines):
        self.bad += 1
        if self.bad > 12:
            self.more.append(name)
            return
        for l in lines:
            print('DIFF %s: %s' % (name, l))
        ops = self.e.get(name, {}).get('ops', [])
        if ops:
            print('     %s was made by: %s' % (name, '; '.join(told(ops)[-6:])))


def told(ops):
    return ['write %d: %d bytes at %d' % (o[2], o[4], o[3]) if o[0] == 'w' else 'truncate to %d' % o[1] for o in ops]


class File(object):
    """One file under test and its model. Every write says its tag, its number and its offset."""
    def __init__(self, st, name, tag=None, ops=(), gen=0):
        self.st, self.name, self.tag, self.gen = st, name, tag or name, gen
        self.path, self.m, self.fd = st.path(name), Model(ops), None

    def open(self, flags=os.O_RDWR, mode=0o644):
        return os.open(self.path, flags, mode)

    def make(self, size, sync, step=B * 4):
        fd = self.open(os.O_RDWR | os.O_CREAT | os.O_TRUNC)
        at = 0
        while at < size:
            self.w(at, min(step, size - at), fd, same=at > 0)
            at += step
        if sync:
            os.fsync(fd)
        os.close(fd)

    def next(self, off, n, same=False):
        self.gen += 0 if same else 1
        self.m.play(['w', self.tag, self.gen, off, n])
        return data(self.tag, self.gen, off, n)

    def w(self, off, n, fd=None, same=False):
        pwrite(self.fd if fd is None else fd, off, self.next(off, n, same))

    def append(self, n, fd):
        pwrite(fd, None, self.next(self.m.size, n))

    def cut(self, size, fd=None):
        os.ftruncate(self.fd if fd is None else fd, size)
        self.m.play(['t', size])

    def map(self, writes, flush):
        """Each (offset, length) written through one shared mapping of the whole file."""
        mm = mmap.mmap(self.fd, self.m.size, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE)
        for off, n in writes:
            mm[off:off + n] = self.next(off, n)
        if flush:
            mm.flush()
        mm.close()

    def emptied(self):
        self.m.play(['t', 0])

    def entry(self):
        return {'kind': 'model', 'ops': self.m.ops, 'gen': self.gen, 'tag': self.tag}


def scattered(tag, count, size, most):
    r = random.Random(tag)
    return [(r.randrange(size - most), r.randrange(1, most)) for _ in range(count)]


def writes(*ws):
    def case(f):
        for off, n in ws:
            f.w(off, n)
    return case


def c_append(f):
    fd = f.open(os.O_WRONLY | os.O_APPEND)
    for n in (777, 1, 5000):
        f.append(n, fd)
    os.close(fd)


def c_partapp(f):
    f.w(5000, 9)
    c_append(f)
    f.w(3 * B + 17, 40)


def c_reapp(f):
    for n in (10, 4096, 3, 65536, 100):
        fd = f.open(os.O_WRONLY | os.O_APPEND)
        f.append(n, fd)
        os.close(fd)


def c_truncdn(f):
    f.cut(100001)
    f.w(100001 - 5, 300)


def c_truncup(f):
    f.cut(SIZE + B + 5)
    f.w(SIZE + 65000, 20)


def c_truncdu(f):
    f.cut(70001)
    f.cut(200000)


def c_truncduw(f):
    f.w(150000, 100)
    f.cut(70001)
    f.cut(200000)
    f.w(180001, 4096)


def c_hole(f):
    f.w(SIZE + 3 * B + 11, 500)
    f.w(SIZE + B + 100, 33)


def otrunc(size):
    def case(f):
        fd = f.open(os.O_WRONLY | os.O_TRUNC)
        f.emptied()
        f.w(0, size, fd)
        os.close(fd)
    return case


def outside(f, off, n):
    """A file outside the volume holding f's next write, of n bytes at off."""
    t = tempfile.NamedTemporaryFile(dir=f.st.state)
    t.write(f.next(off, n))
    t.flush()
    return t


def c_cpover(f):
    f.emptied()
    with outside(f, 0, 150001) as t:
        subprocess.check_call(['/bin/cp', t.name, f.path])


def c_dd(f):
    with outside(f, 77000, 3000) as t:
        with open(os.devnull, 'w') as null:
            subprocess.check_call(['/bin/dd', 'if=' + t.name, 'of=' + f.path, 'bs=1000', 'seek=77', 'conv=notrunc'], stderr=null)


def c_mmap(f):
    f.map([(5000, 9), (3 * P, P), (2 * B - 20, 40), (f.m.size - 1, 1)], True)


def c_mmapnos(f):
    f.map([(5000, 9), (3 * P, P), (2 * B - 20, 40), (f.m.size - 1, 1)], False)


def c_mmapmix(f):
    f.w(20 * P + 5, 3000)
    f.map([(20 * P + 1000, 100), (21 * P, 50), (40 * P + 1, 2 * P)], False)
    f.w(41 * P, 77)
    f.map([(41 * P + 30, 10)], True)
    f.w(5, 5)


def c_mmapsee(f):
    mm = mmap.mmap(f.fd, f.m.size, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE)
    f.w(9 * P + 9, 6000)
    seen = mm[9 * P:12 * P]
    if seen != f.m.get(9 * P, 3 * P):
        f.st.diff(f.name, ['a mapping does not see a write: ' + l for l in diffs(f.m.get(9 * P, 3 * P), seen, 9 * P)])
    mm[30 * P + 3:30 * P + 103] = f.next(30 * P + 3, 100)
    got = pread(f.fd, 30 * P, P)
    if got != f.m.get(30 * P, P):
        f.st.diff(f.name, ['read() does not see a mapped write: ' + l for l in diffs(f.m.get(30 * P, P), got, 30 * P)])
    mm.close()


def c_twofd(f):
    a, b = f.open(), f.open()
    for i in range(12):
        f.w(i * 23001 + 7, 500, (a, b)[i % 2])
        got = pread((b, a)[i % 2], i * 23001, 600)
        if got != f.m.get(i * 23001, 600):
            f.st.diff(f.name, ['the other descriptor reads: ' + l for l in diffs(f.m.get(i * 23001, 600), got, i * 23001)])
    os.close(a)
    os.close(b)


def c_rename(f):
    f.w(9000, 100)
    old, f.name = f.name, f.name + 'x'
    os.rename(f.path, f.st.path(f.name))
    f.path = f.st.path(f.name)
    f.st.e[old] = {'kind': 'absent'}
    f.w(6 * P + 1, 5000)


def replace(f, size, sync):
    """The save by rename: a new file beside f, renamed over it. f's model becomes the new file's."""
    n = File(f.st, f.name + 't', tag=f.tag, gen=f.gen)
    n.make(size, sync, step=30001)
    os.rename(n.path, f.path)
    f.m, f.gen = n.m, n.gen
    f.st.e[n.name] = {'kind': 'absent'}


def c_renover(f):
    old, fd = f.m, f.open(os.O_RDONLY)
    replace(f, 200003, True)
    got = pread(fd, 0, old.size)
    if got != old.get(0, old.size):
        f.st.diff(f.name, ['the replaced file, still open, reads: ' + l for l in diffs(old.get(0, old.size), got, 0)])
    os.close(fd)
    fd = f.open()
    f.w(P + 5, 50, fd)
    os.close(fd)


def c_unlink(f):
    fd = f.open()
    os.unlink(f.path)
    gone, f.m, note = f.m, Model(), b'written to the unlinked file'
    f.make(120001, False)
    want = bytearray(gone.get(0, gone.size))
    for off in (5 * P + 3, 2 * B):
        pwrite(fd, off, note)
        want[off:off + len(note)] = note
    got = pread(fd, 0, gone.size)
    if got != bytes(want):
        f.st.diff(f.name, ['the unlinked file, still open, reads: ' + l for l in diffs(bytes(want), got, 0)])
    os.close(fd)


def c_pagedb(f):
    """What SQLite's rollback journal does: the old pages to a journal, fsync, pages in place, fsync, the journal deleted."""
    j = f.name + 'j'
    for n in range(4):
        pages = [0] + sorted(set(p for p, _ in scattered('%s%d' % (f.tag, n), 6, f.m.size // 1024 - 1, 2)))
        fd = os.open(f.st.path(j), os.O_RDWR | os.O_CREAT | os.O_EXCL, 0o644)
        pwrite(fd, 512, b''.join([f.m.get(p * 1024, 1024) for p in pages]))
        os.fsync(fd)
        pwrite(fd, 0, b'journal header')
        os.fsync(fd)
        os.close(fd)
        for p in pages:
            f.w(p * 1024, 1024)
        os.fsync(f.fd)
        os.unlink(f.st.path(j))
    f.st.e[j] = {'kind': 'absent'}


def c_nocache(f):
    fcntl.fcntl(f.fd, F_NOCACHE, 1)
    for off, n in ((B, B), (B + 5 * P, P), (3 * B + 2 * P, B), (100, 5000)):
        f.w(off, n)
    # 512-byte offsets, from and into page-aligned memory (a mapping): the I/O a kernel is likeliest to pass on without its cache
    for off, n in ((2 * B + 512, 512), (2 * B + 5 * 512, P), (3 * B - 512, B + 1024)):
        out, back = mmap.mmap(-1, n), mmap.mmap(-1, n)
        out[:] = f.next(off, n)
        os.lseek(f.fd, off, os.SEEK_SET)
        if os.write(f.fd, out) != n:
            raise OSError('a short write at %d' % off)
        got = ctypes.CDLL(None).pread(f.fd, ctypes.byref(ctypes.c_char.from_buffer(back)), ctypes.c_size_t(n), ctypes.c_longlong(off))
        if got != n or back[:] != f.m.get(off, n):
            f.st.diff(f.name, ['an aligned uncached read of %d at %d gave %d: ' % (n, off, got) + l for l in diffs(f.m.get(off, n), back[:], off)] or ['read %d of %d' % (got, n)])


def c_fullsync(f):
    f.w(7 * P + 100, 5000)
    fcntl.fcntl(f.fd, F_FULLFSYNC)
    f.w(9 * P + 100, 5000)


def c_seqodd(f):
    fd = f.open(os.O_WRONLY | os.O_TRUNC)
    f.emptied()
    while f.m.size < 3 * B:
        f.w(f.m.size, 4097, fd)
    os.close(fd)


def c_syncevery(f):
    for off, n in scattered(f.tag, 12, SIZE, 300):
        f.w(off, n)
        os.fsync(f.fd)


CASES = [
    ('byte0', writes((0, 1))), ('bytemid', writes((5000, 1))), ('bytelast', writes((SIZE - 1, 1))),
    ('start64k', writes((2 * B, 9))), ('page5', writes((5 * P, P))), ('pages3', writes((5 * P, 3 * P))),
    ('over4k', writes((9 * P - 50, 100))), ('over64k', writes((B - 50, 100))),
    ('pages64k', writes((B - 3 * P, 6 * P))), ('over256k', writes((4 * B - 333, 700))),
    ('whole64k', writes((B, B))), ('shift64k', writes((B + P, B))), ('unaligned', writes((12345, 100000))),
    ('two', writes((5 * P, 9), (20 * P, 9))), ('samepage', writes((5 * P + 8, 9), (5 * P + 100, 9), (5 * P + 12, 2))),
    ('forward', writes(*[(o, 7) for o in range(100, SIZE - 10, 9001)])),
    ('backward', writes(*[(o, 7) for o in range(100, SIZE - 10, 9001)][::-1])),
    ('many', lambda f: writes(*scattered(f.tag, 60, SIZE, 6000))(f)),
    ('overend', writes((SIZE - 10, 50))), ('append', c_append), ('partapp', c_partapp), ('reapp', c_reapp),
    ('truncdn', c_truncdn), ('truncup', c_truncup), ('truncdu', c_truncdu), ('truncduw', c_truncduw), ('hole', c_hole),
    ('otrunc', otrunc(50001)), ('otruncl', otrunc(400003)), ('cpover', c_cpover), ('dd', c_dd),
    ('mmap', c_mmap), ('mmapnos', c_mmapnos), ('mmapmix', c_mmapmix), ('mmapsee', c_mmapsee), ('twofd', c_twofd),
    ('rename', c_rename), ('renover', c_renover), ('unlink', c_unlink), ('pagedb', c_pagedb),
    ('nocache', c_nocache), ('fullsync', c_fullsync), ('seqodd', c_seqodd), ('syncevery', c_syncevery),
    ('untouched', lambda f: None),
]


def refused(st, name, e):
    st.bad += 1
    st.e.pop(name, None)
    print('REFUSED %s: %s' % (name, e))


def one(st, name, case, make, sync):
    f = File(st, name) if make else File(st, name, ops=st.e[name]['ops'], gen=st.e[name]['gen'])
    try:
        if make:
            f.make(SIZE, sync)
        f.fd = f.open()
        case(f)
        if sync:
            os.fsync(f.fd)
        os.close(f.fd)
    except (IOError, OSError, mmap.error, subprocess.CalledProcessError) as e:
        return refused(st, name, e)
    st.e[f.name] = f.entry()


def big(st):
    f = File(st, 'big')
    f.make(40 * B + 5, True)
    f.fd = f.open()
    for off, n in ((16 * B - 100, 200), (16 * B + 3 * P, 16 * B), (39 * B + 1, 9)):
        f.w(off, n)
    os.close(f.fd)
    st.e['big'] = f.entry()
    if st.fs not in HOLES:
        print('# past4g: not on %s (not known to keep holes)' % st.fs)
        return
    f = File(st, 'past4g')
    fd = f.open(os.O_RDWR | os.O_CREAT)
    # platform: macFUSE writes out the zeros between the end of a file and a write past it (a write at 4 GiB + 64 KiB filled a 128 MB
    #           ext4 volume, 72892416 bytes into the file); ftruncate leaves a hole
    f.cut(G4 + 3 * B + 11, fd)
    for off, n in ((G4 + B, 2 * B), (G4 - 100, 200), (G4 + B + 5 * P, 9), (5000, 100)):
        f.w(off, n, fd)
        os.fsync(fd)
    os.close(fd)
    st.e['past4g'] = f.entry()


def sql_rows(n):
    return [(i, data('sqlite', i + (1000 if i % 7 == 0 else 0), i * 1000, 100 + i % 900).decode()) for i in range(n)]


def sql_write(st):
    db = sqlite3.connect(st.path('sq.W'))
    db.execute('pragma page_size=1024')
    db.execute('create table t(i integer primary key, v text)')
    db.executemany('insert into t values(?,?)', [(i, 'first %d' % i) for i in range(400)])
    db.commit()
    rows = sql_rows(400)
    for k in range(0, 400, 40):
        db.executemany('update t set v=? where i=?', [(v, i) for i, v in rows[k:k + 40]])
        db.commit()
    db.close()
    st.e['sq.W'] = {'kind': 'sqlite', 'rows': 400}
    st.e['sq.W-journal'] = {'kind': 'absent'}


def sql_check(st, name, e):
    d = tempfile.mkdtemp()
    try:
        c = os.path.join(d, 'db')
        shutil.copyfile(st.path(name), c)
        db = sqlite3.connect(c)
        said = [r[0] for r in db.execute('pragma integrity_check')]
        rows = [(i, v) for i, v in db.execute('select i, v from t order by i')]
        db.close()
        out = [] if said == ['ok'] else ['SQLite integrity_check: ' + '; '.join(said)[:300]]
        wrong = [r[0] for r, w in zip(rows, sql_rows(e['rows'])) if r != w]
        if wrong or len(rows) != e['rows']:
            out.append('%d rows, %d wrong, from row %s' % (len(rows), len(wrong), wrong[:1]))
        return out
    except (IOError, OSError, sqlite3.Error) as x:
        return ['SQLite: %s' % x]
    finally:
        shutil.rmtree(d)


def setx(path, name, d, pos=0):
    f = ctypes.CDLL(None, use_errno=True).setxattr
    if f(path.encode(), name.encode(), d, ctypes.c_size_t(len(d)), ctypes.c_uint32(pos), 0):
        e = ctypes.get_errno()
        raise OSError(e, 'setxattr %s: %s' % (name, os.strerror(e)))


def getx(path, name):
    b = ctypes.create_string_buffer(1 << 20)
    f = ctypes.CDLL(None, use_errno=True).getxattr
    f.restype = ctypes.c_ssize_t
    n = f(path.encode(), name.encode(), b, ctypes.c_size_t(len(b)), ctypes.c_uint32(0), 0)
    if n < 0:
        e = ctypes.get_errno()
        raise OSError(e, 'getxattr %s: %s' % (name, os.strerror(e)))
    return b.raw[:n]


def mac_xattrs(st):
    """Attributes written whole, then again shorter and longer, and a resource fork written in part, beside file data."""
    for name, attr, first, again in (('xa.small', 'dev.mavergreen.t', 100, 60), ('xa.grow', 'dev.mavergreen.t', 60, 2000),
                                     ('xa.finder', 'com.apple.FinderInfo', 32, 32), ('xa.fork', 'com.apple.ResourceFork', 900, 1500)):
        f = File(st, name)
        f.make(B + 5, False)
        st.e[name] = f.entry()
        # platform: HFS+ keeps fields of its own in the last 16 bytes of com.apple.FinderInfo: of 16 written there 4 read back otherwise
        whole = 16 if attr == 'com.apple.FinderInfo' else again
        want = data(name, 2, 0, whole) + b'\0' * (again - whole)
        try:
            setx(f.path, attr, data(name, 1, 0, min(first, whole)) + want[whole:])
            setx(f.path, attr, want)
        except OSError as e:
            print('# %s: refused, so nothing to lose: %s' % (name, e))
            continue
        st.e[name + ':x'] = {'kind': 'xattr', 'file': name, 'attr': attr, 'hex': binascii.hexlify(want).decode()}
    f = File(st, 'xa.part')
    f.make(B + 5, False)
    st.e['xa.part'] = f.entry()
    want = bytearray(data('xa.part', 1, 0, 1500))
    try:
        fd = os.open(f.path + '/..namedfork/rsrc', os.O_RDWR | os.O_CREAT, 0o644)
        try:
            pwrite(fd, 0, bytes(want))
            pwrite(fd, 700, data('xa.part', 2, 700, 90))
            want[700:790] = data('xa.part', 2, 700, 90)
        finally:
            os.close(fd)
    except OSError as e:
        print('# xa.part: a write of the resource fork in part was refused: %s' % e)
        return
    st.e['xa.part:x'] = {'kind': 'xattr', 'file': 'xa.part', 'attr': 'com.apple.ResourceFork', 'hex': binascii.hexlify(bytes(want)).decode()}


def do_base(st):
    for c, _ in CASES:
        f = File(st, c + '.C')
        f.make(SIZE, False)
        st.e[f.name] = f.entry()


def do_warm(st):
    for v in 'SN':
        for c, case in CASES:
            one(st, c + '.' + v, case, True, v == 'S')
    for step in (big, sql_write, mac_xattrs):
        try:
            step(st)
        except (IOError, OSError, sqlite3.Error) as e:
            refused(st, step.__name__, e)


def do_cold(st):
    for c, case in CASES:
        one(st, c + '.C', case, False, False)
    try:
        db = sqlite3.connect(st.path('sq.W'))
        db.executemany('update t set v=? where i=?', [('changed', i) for i in range(0, 400, 9)])
        db.commit()
        db.executemany('update t set v=? where i=?', [(v, i) for i, v in sql_rows(400)[::9]])
        db.commit()
        db.close()
    except sqlite3.Error as e:
        st.diff('sq.W', ['SQLite, changing it after a remount: %s' % e])


def do_thin(st):
    for name in sorted(st.e):
        if name.split('.')[-1] in ('S', 'N', 'Sx', 'Nx') and st.e[name]['kind'] == 'model':
            os.unlink(st.path(name))
            st.e[name] = {'kind': 'absent'}


def do_random(st, seed, rnd, ops, seconds=0):
    """What fsx does, on four files, with rename, replacement and a second descriptor as well."""
    r = random.Random('%s/%s' % (seed, rnd))
    most, end = 12 * B, time.time() + float(seconds or 1e9)
    fs = []
    for n in ['r%d' % i for i in range(4)]:
        e = st.e.get(n)
        f = File(st, n, tag=e and e['tag'], ops=e['ops'] if e else (), gen=e['gen'] if e else 0)
        f.fd = f.open(os.O_RDWR | os.O_CREAT)
        fs.append(f)
    log, done = [], 0

    def length():
        return max(1, min(int(2 ** r.uniform(0, 17.6)), 200000))

    def offset(top):
        o = r.randrange(top + 1)
        return o if r.random() < 0.6 else o // P * P if r.random() < 0.7 else o // B * B
    kinds = ['write'] * 30 + ['read'] * 18 + ['map'] * 12 + ['mapread'] * 5 + ['append'] * 8 + ['cut'] * 8 + ['fsync'] * 5 + \
        ['reopen'] * 6 + ['second'] * 5 + ['rename'] * 2 + ['replace'] * 1 + ['empty'] * 1
    while done < ops and time.time() < end:
        done += 1
        i, kind = r.randrange(4), r.choice(kinds)
        f, a, b = fs[i], r.random(), length()
        size = f.m.size
        said = ''
        if kind in ('write', 'second'):
            off = offset(min(most - b, size + (100000 if a < 0.2 else 0)))
            fd = f.fd if kind == 'write' else f.open()
            f.w(off, b, fd)
            if fd != f.fd:
                os.close(fd)
            said = '%d at %d' % (b, off)
        elif kind in ('read', 'mapread') and size:
            off = r.randrange(size)
            b = min(b, size - off)
            if kind == 'read':
                got = pread(f.fd, off, b)
            else:
                mm = mmap.mmap(f.fd, size, mmap.MAP_SHARED, mmap.PROT_READ)
                got = mm[off:off + b]
                mm.close()
            said = '%d at %d' % (b, off)
            if got != f.m.get(off, b):
                st.e[f.name] = f.entry()
                st.diff(f.name, ['round %s, operation %d (%s %s): %s' % (rnd, done, kind, said, l) for l in diffs(f.m.get(off, b), got, off)])
                print('     the operations before it: ' + '; '.join(log[-12:]))
                break
        elif kind == 'map' and size:
            off = offset(size - 1)
            b = min(b, size - off)
            f.map([(off, b)], a < 0.5)
            said = '%d at %d%s' % (b, off, ' msync' if a < 0.5 else '')
        elif kind == 'append' and size + b < most:
            fd = f.open(os.O_WRONLY | os.O_APPEND)
            f.append(b, fd)
            os.close(fd)
            said = str(b)
        elif kind == 'cut':
            to = offset(size) if a < 0.7 else min(most, size + b)
            f.cut(to)
            said = '%d to %d' % (size, to)
        elif kind == 'fsync':
            os.fsync(f.fd)
        elif kind == 'reopen':
            os.close(f.fd)
            f.fd = f.open()
        elif kind == 'rename':
            o, tmp = fs[(i + 1) % 4], st.path('swap')
            os.rename(f.path, tmp)
            os.rename(o.path, f.path)
            os.rename(tmp, o.path)
            f.name, o.name, f.path, o.path = o.name, f.name, o.path, f.path
            said = 'with ' + o.name
        elif kind == 'replace':
            os.close(f.fd)
            replace(f, b, a < 0.5)
            f.fd = f.open()
            said = 'by %d' % b
        elif kind == 'empty':
            os.close(f.fd)
            f.fd = f.open(os.O_RDWR | os.O_TRUNC)
            f.emptied()
        log.append('%d: %s %s %s' % (done, kind, f.name, said))
    for f in fs:
        os.close(f.fd)
        f.m.ops = f.m.ops[max([0] + [i for i, op in enumerate(f.m.ops) if op == ['t', 0]]):]
        st.e[f.name] = f.entry()
    st.e['swap'] = {'kind': 'absent'}
    with open(os.path.join(st.state, 'random-%s.log' % rnd), 'w') as o:
        o.write('\n'.join(log) + '\n')
    print('# random: seed %s, round %s, %d operations; the same again: integrity.py random DIR STATE %s %s %s %d' % (seed, rnd, done, st.fs, seed, rnd, done))


def do_durable(st):
    for name, ops in (('du.new', []), ('du.part', [(5 * P, 9), (2 * B - 7, 5000)]), ('du.save', None)):
        f = File(st, name)
        f.make(SIZE, True)
        if ops is None:
            replace(f, 200003, True)
        f.fd = f.open()
        for off, n in ops or []:
            f.w(off, n)
        os.fsync(f.fd)
        os.close(f.fd)
        st.e[name] = f.entry()
    d = os.open(st.d, os.O_RDONLY)
    os.fsync(d)
    os.close(d)


def do_race(st):
    """A reader finds, at every offset, a whole record for that offset, from one write or another."""
    f = File(st, 'race')
    f.make(4 * B, True)
    f.fd = f.open()
    stop, bad = [], []

    def reader(seed):
        r, fd = random.Random(seed), os.open(f.path, os.O_RDONLY)
        while not stop and not bad:
            off = r.randrange(4 * B // REC - 200) * REC
            got = pread(fd, off, 200 * REC)
            for k in range(0, 200 * REC, REC):
                m = RECORD.match(got[k:k + REC])
                if not m or int(m.group(3)) != off + k:
                    bad.append('while it was written, offset %d read %s' % (off + k, whose(got, k, off)))
                    break
        os.close(fd)
    ts = [threading.Thread(target=reader, args=(i,)) for i in (1, 2)]
    for t in ts:
        t.start()
    r, end = random.Random(3), time.time() + 3
    try:
        while time.time() < end and not bad and f.gen < 2000:
            n = r.randrange(1, 300)
            f.w(r.randrange(4 * B // REC - n) * REC, n * REC)
    finally:
        stop.append(1)
        for t in ts:
            t.join()
    os.close(f.fd)
    st.e['race'] = f.entry()
    if bad:
        st.diff('race', bad[:2])


def do_fill(st):
    f = File(st, 'fill.S')
    fd, kept = f.open(os.O_RDWR | os.O_CREAT), 0
    try:
        while True:
            pwrite(fd, kept, data(f.tag, 0, kept, 16 * B))
            os.fsync(fd)
            kept += 16 * B
    except (IOError, OSError) as e:
        why = e
    for step in (lambda: os.ftruncate(fd, kept), lambda: os.close(fd)):
        try:
            step()
        except OSError as e:
            print('# fill: then: %s' % e)
    f.m.play(['w', f.tag, 0, 0, kept])
    st.e['fill.S'] = f.entry()
    print('# fill: %d MiB fsynced, then: %s' % (kept >> 20, why))
    f = File(st, 'fill.N')
    said, fd = [], None
    try:
        fd = f.open(os.O_RDWR | os.O_CREAT)
        f.w(0, 32 * B, fd)
    except (IOError, OSError) as e:
        said.append('%s' % e)
    if fd is not None:
        try:
            os.close(fd)
        except OSError as e:
            said.append('close: %s' % e)
    if said:
        print('# fill: 2 MiB more, not fsynced, was refused (%s)' % '; '.join(said))
    else:
        print('# fill: 2 MiB more, not fsynced: write and close said it was written')
        st.e['fill.N'] = f.entry()


def do_check(st, label, mac=True, only=False):
    for name in sorted(st.e):
        e, lines = st.e[name], []
        if e['kind'] == 'absent':
            if os.path.lexists(st.path(name)):
                lines = ['it is there, though it was renamed or deleted']
        elif e['kind'] == 'sqlite':
            lines = sql_check(st, name, e)
        elif e['kind'] == 'xattr':
            if mac:
                try:
                    have, want = getx(st.path(e['file']), e['attr']), binascii.unhexlify(e['hex'])
                    lines = [] if have == want else diffs(want, have, 0)
                except OSError as x:
                    lines = [str(x)]
        else:
            m = Model(e['ops'])
            if m.sum() != e['sum']:
                lines = ['the checker made other data than the writer: a fault of this test']
            else:
                first = 'odd' if int(hashlib.sha256(name.encode()).hexdigest(), 16) % 2 else 'even'
                lines = compare(st.path(name), m, first)
                if lines and not compare(st.path(name), m, 'even'):
                    lines.append('read again, in order, it was right')
        if lines:
            st.diff(name, lines)
    extra = [x for x in os.listdir(st.d) if x not in st.e and x != 'fill.N' and x not in PLATFORM_FILES and not x.startswith('._')]
    if extra and not only:
        st.bad += 1
        print('DIFF: names nobody made: %s' % ' '.join(sorted(extra)[:10]))
    if st.more:
        print('DIFF too, said no more of: %s' % ' '.join(st.more))
    print('# %s: %d of %d entries wrong' % (label, st.bad, len(st.e)))


def main(a):
    if len(a) < 4 or a[0] not in ('base', 'warm', 'cold', 'thin', 'random', 'durable', 'race', 'fill', 'check'):
        sys.stderr.write('usage: integrity.py base|warm|cold|thin|random|durable|race|fill|check DIR STATE FS ...\n')
        return 2
    st = State(a[1], a[2], a[3])
    if a[0] == 'check':
        do_check(st, a[4], '--no-mac' not in a, '--only' in a)
        return 1 if st.bad else 0
    v = os.statvfs(st.d)
    if os.stat(st.d).st_dev == os.stat(st.state).st_dev or v.f_blocks * v.f_frsize > 1 << 30:
        sys.stderr.write('integrity.py %s: %s is not on a volume of its own of at most 1 GiB: nothing written\n' % (a[0], st.d))
        return 2
    if a[0] == 'random':
        do_random(st, a[4], a[5], int(a[6]), a[7] if len(a) > 7 else 0)
    else:
        try:
            globals()['do_' + a[0]](st)
        except (IOError, OSError) as e:
            refused(st, a[0], e)
    st.save()
    return 1 if st.bad else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
