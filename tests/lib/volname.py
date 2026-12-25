# platform: macOS-only -- setattrlist(ATTR_VOL_NAME) through libSystem, on a 10.9 guest's linuxfs mount
# usage: python volname.py MOUNTPOINT NAME [--refused]   (a read-write linuxfs volume; renames it to NAME, as DiskArbitration does, and reads
#        the name back; with --refused, the rename must fail and the name stay)
# spec: patches/lkl/0024-lklfuse-setvolname.patch -- setattrlist(ATTR_VOL_NAME) on the mount point is DiskArbitration's rename (dtrace, 10.9.5)
import ctypes, struct, sys
libc = ctypes.CDLL('/usr/lib/libSystem.B.dylib', use_errno=True)
ATTR_BIT_MAP_COUNT, ATTR_VOL_INFO, ATTR_VOL_NAME = 5, 0x80000000, 0x2000
class AttrList(ctypes.Structure):
    _fields_ = [('bitmapcount', ctypes.c_ushort), ('reserved', ctypes.c_ushort), ('commonattr', ctypes.c_uint),
                ('volattr', ctypes.c_uint), ('dirattr', ctypes.c_uint), ('fileattr', ctypes.c_uint), ('forkattr', ctypes.c_uint)]
mp, name = sys.argv[1], sys.argv[2]
al = AttrList(ATTR_BIT_MAP_COUNT, 0, 0, ATTR_VOL_INFO | ATTR_VOL_NAME, 0, 0, 0)
raw = name + '\0'
buf = ctypes.create_string_buffer(8 + len(raw))
struct.pack_into('iI', buf, 0, 8, len(raw))
buf[8:8 + len(raw)] = raw
rc = libc.setattrlist(mp, ctypes.byref(al), buf, len(buf), 0)
err = ctypes.get_errno()
out = ctypes.create_string_buffer(1024)
rc2 = libc.getattrlist(mp, ctypes.byref(al), out, 1024, 0)
got = None
if rc2 == 0:
    off, ln = struct.unpack_from('iI', out.raw, 4)
    got = out.raw[4 + off:4 + off + ln].rstrip('\0')
print 'setattrlist(ATTR_VOL_NAME, %r) rc=%d errno=%d; getattrlist names it %r' % (name, rc, err if rc else 0, got)
if sys.argv[3:] == ['--refused']:
    if rc == 0 or got == name:
        print 'volname: FAIL (not refused)'; sys.exit(1)
    print 'volname: ok (refused)'; sys.exit(0)
if rc != 0 or got != name:
    print 'volname: FAIL'; sys.exit(1)
print 'volname: ok'
