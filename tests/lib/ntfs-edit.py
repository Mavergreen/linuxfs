# platform: host-agnostic -- edits an NTFS image file in place
#   usage: ntfs-edit.py dirty|badmirror|badfile|badroot|nolog|loop|log1.1|log2.0|log3.0[-open][-torn1|-torn2|-old1.1|-new1.1|-none1|-none2] IMAGE
#          dirty: sets VOLUME_IS_DIRTY (1) in $Volume's $VOLUME_INFORMATION flags, as Windows leaves it, in the MFT and its mirror
#          ($MFTMirr, which ntfs-3g compares); the record's update sequence fixups are left alone (the flags never sit at a sector's end).
#          badmirror: garbage in the $MFTMirr copy of record 1. badfile: the MFT record of hiberfil.sys loses its magic, so the root directory
#          names a file that cannot be opened. badroot: the root directory's record does. nolog: $LogFile's does. loop: the first block of the root directory's index has itself
#          for its only child (the directory must have such a block).
#          logV: the two restart pages of $LogFile, as Windows writes them: version V, one client ("NTFS"), closed and clean, or with -open in
#          use; fixups done, 0xff after them. -torn1 or -torn2: that page's second sector is of an older write. -old1.1, -new1.1: the second
#          page is version 1.1, with a lower or a higher LSN. -none1, -none2: that page is zeroes.
import struct, sys
what, f = sys.argv[1], open(sys.argv[2], 'r+b')
b = f.read(512)
bps, spc = struct.unpack_from('<HB', b, 0x0b); cpr = struct.unpack_from('<b', b, 0x40)[0]
rs = 1 << -cpr if cpr < 0 else cpr * spc * bps
mft, mirr = (lcn * spc * bps for lcn in struct.unpack_from('<QQ', b, 0x30))
def smash(off):
    f.seek(off); assert f.read(4) == b'FILE'
    f.seek(off); f.write(b'gone')
if what == 'dirty':
    for off in (mft + 3 * rs, mirr + 3 * rs):
        f.seek(off); r = bytearray(f.read(rs))
        a = struct.unpack_from('<H', r, 0x14)[0]
        while struct.unpack_from('<I', r, a)[0] != 0x70: a += struct.unpack_from('<I', r, a + 4)[0]
        v = a + struct.unpack_from('<H', r, a + 0x14)[0] + 10
        assert v % bps < bps - 2
        f.seek(off + v); f.write(struct.pack('<H', struct.unpack_from('<H', r, v)[0] | 1))
elif what == 'badmirror':
    f.seek(mirr + rs + 200); f.write(b'linuxfs first aid test damage!!')
elif what == 'badfile':
    for n in range(24, 256):    # after the system files' records; the MFT of a new image is in one piece
        f.seek(mft + n * rs); r = f.read(rs)
        if r[:4] == b'FILE' and 'hiberfil.sys'.encode('utf-16-le') in r: smash(mft + n * rs); break
    else: sys.exit('ntfs-edit.py: no record of hiberfil.sys')
elif what == 'badroot': smash(mft + 5 * rs)
elif what == 'nolog': smash(mft + 2 * rs)
elif what == 'loop' or what.startswith('log'):
    def unfix(r):
        uo, uc = struct.unpack_from('<HH', r, 4)
        for i in range(1, uc):
            assert r[i * 512 - 2:i * 512] == r[uo:uo + 2]
            r[i * 512 - 2:i * 512] = r[uo + 2 * i:uo + 2 * i + 2]
        return r
    def data(rec, kind):    # where the first run of record REC's attribute KIND is
        f.seek(mft + rec * rs); r = unfix(bytearray(f.read(rs)))
        a = struct.unpack_from('<H', r, 0x14)[0]
        while struct.unpack_from('<I', r, a)[0] != kind:
            assert struct.unpack_from('<I', r, a)[0] != 0xffffffff
            a += struct.unpack_from('<I', r, a + 4)[0]
        assert r[a + 8] == 1
        p = a + struct.unpack_from('<H', r, a + 0x20)[0]; nl, no = r[p] & 15, r[p] >> 4
        n = int.from_bytes(r[p + 1:p + 1 + nl], 'little'); lcn = int.from_bytes(r[p + 1 + nl:p + 1 + nl + no], 'little', signed=True)
        return lcn * spc * bps, n * spc * bps, struct.unpack_from('<Q', r, a + 0x30)[0]
    if what == 'loop':
        at = data(5, 0xa0)[0]; f.seek(at); h = bytearray(f.read(512)); assert h[:4] == b'INDX'
        e = 0x18 + struct.unpack_from('<I', h, 0x18)[0]; assert e + 24 <= 510
        struct.pack_into('<I', h, 0x1c, e - 0x18 + 24); h[0x24] = 1    # an index node, not a leaf
        h[e:e + 24] = struct.pack('<QHHHHQ', 0, 24, 0, 3, 0, struct.unpack_from('<Q', h, 0x10)[0])
        f.seek(at); f.write(h)
    else:
        v, *mods = what[3:].split('-'); at, run, size = data(2, 0x80); assert run >= 8192
        def page(v, lsn, usn):
            major, minor = map(int, v.split('.')); p = bytearray(4096); opened = 'open' in mods
            struct.pack_into('<4sHHQIIHHH', p, 0, b'RSTR', 0x1e, 9, 0, 4096, 4096, 0x30, minor, major)
            #       the area: LSN, clients, free, in use, flags, sequence bits, its length, the clients' offset, the log's size, ...
            struct.pack_into('<QHHHHIHHQIHHII', p, 0x30, lsn, 1, 0xffff if opened else 0, 0 if opened else 0xffff, 0 if opened else 2,
                             67 - size.bit_length(), 0xe0, 0x40, size, 0, 0x30, 0x40, 1, 0)
            struct.pack_into('<QQHHH6xI', p, 0x70, lsn, lsn, 0xffff, 0xffff, 0, 8); p[0x90:0x98] = 'NTFS'.encode('utf-16-le')
            struct.pack_into('<H', p, 0x1e, usn)
            for i in range(1, 9): p[0x1e + 2 * i:0x20 + 2 * i] = p[i * 512 - 2:i * 512]; struct.pack_into('<H', p, i * 512 - 2, usn)
            return p
        one, two = page(v, 0x100000, 7), page('1.1' if 'old1.1' in mods or 'new1.1' in mods else v, 0x200000 if 'new1.1' in mods else 0x80000 if 'old1.1' in mods else 0x100000, 7)
        for n, p in (('1', one), ('2', two)):
            if 'torn' + n in mods: struct.pack_into('<H', p, 1022, 6)
            if 'none' + n in mods: p[:] = bytes(4096)
        f.seek(at); f.write(one + two + b'\xff' * (run - 8192))
else: sys.exit('ntfs-edit.py: ' + what + '?')
