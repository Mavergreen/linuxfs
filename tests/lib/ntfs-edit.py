# platform: host-agnostic -- edits an NTFS image file in place
#   usage: ntfs-edit.py dirty|badmirror|badfile|badroot IMAGE
#          dirty: sets VOLUME_IS_DIRTY (1) in $Volume's $VOLUME_INFORMATION flags, as Windows leaves it, in the MFT and its mirror
#          ($MFTMirr, which ntfs-3g compares); the record's update sequence fixups are left alone (the flags never sit at a sector's end).
#          badmirror: garbage in the $MFTMirr copy of record 1. badfile: the MFT record of hiberfil.sys loses its magic, so the root directory
#          names a file that cannot be opened. badroot: the root directory's record does.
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
else: sys.exit('ntfs-edit.py: ' + what + '?')
