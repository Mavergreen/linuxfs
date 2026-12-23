# platform: macOS-only -- calls setattrlist(2) through ctypes on a mounted linuxfs volume, with 10.9's own python 2.7
# spec: patches/lkl/0023-lklfuse-utime-omit.patch -- setattrlist of ATTR_CMN_MODTIME alone (the access time left as it
#       is, which libfuse passes lklfuse as the host's UTIME_OMIT), as Finder's copy engine sets a copy's modification
#       time: before 0023 it failed with EINVAL on every linuxfs volume, measured on 10.9.5, 2026-12-23.
# usage: python mtime-alone.py MOUNTPOINT   (a writable linuxfs volume; makes and removes MOUNTPOINT/mtime-alone)
import ctypes, ctypes.util, os, struct, sys
libc = ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)
class attrlist(ctypes.Structure):
    _fields_ = [("bitmapcount", ctypes.c_ushort), ("reserved", ctypes.c_ushort), ("commonattr", ctypes.c_uint),
                ("volattr", ctypes.c_uint), ("dirattr", ctypes.c_uint), ("fileattr", ctypes.c_uint),
                ("forkattr", ctypes.c_uint)]
ATTR_CMN_MODTIME, FSOPT_NOFOLLOW = 0x400, 0x1
ATIME, MTIME = 1699999000, 1700001000  # after 1980 and even, which exFAT can hold
p = os.path.join(sys.argv[1], "mtime-alone")
open(p, "w").close()
os.utime(p, (ATIME, 1700000000))
al = attrlist(5, 0, ATTR_CMN_MODTIME, 0, 0, 0, 0)
data = struct.pack("=qq", MTIME, 0)
ctypes.set_errno(0)
rc = libc.setattrlist(p, ctypes.byref(al), data, len(data), FSOPT_NOFOLLOW)
e = ctypes.get_errno() if rc else 0
st = os.stat(p)
os.unlink(p)
print "setattrlist(ATTR_CMN_MODTIME) rc=%d errno=%d; mtime %d, atime %d" % (rc, e, st.st_mtime, st.st_atime)
if rc or int(st.st_mtime) != MTIME or int(st.st_atime) != ATIME:
    print >> sys.stderr, "mtime-alone: FAIL: want rc 0, mtime %d, atime %d" % (MTIME, ATIME)
    sys.exit(1)
print "mtime-alone: ok"
