# platform: macOS-only -- calls getattrlist(2) through ctypes on a mounted linuxfs volume, with 10.9's own python 2.7
# spec: build/package.sh MACFUSE_MIN -- 10.9's getattrlist answers ATTR_CMN_PAROBJID from va_parentid, which macFUSE before
#       5.5.0-mavericks.30 left unset on a volume root: the call failed with EINVAL, and Finder and FSCopyObjectSync failed every
#       copy onto a linuxfs volume with -50 (measured on 10.9.5, 2026-12-21). From .30 the root's parent is 1, as on HFS+, and
#       the request Finder's copy engine makes of the destination root succeeds. A child's parent is FUSE's root node, 1,
#       which need not be the root's own OBJID (lklfuse reports the filesystem's root inode), so it is printed, not compared.
# usage: python root-parent.py ROOT CHILD   (ROOT a linuxfs volume's mount point, CHILD a directory directly in it)
import ctypes, ctypes.util, os, struct, sys
libc = ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)
root, child = sys.argv[1:3]
bad = []
class attrlist(ctypes.Structure):
    _fields_ = [("bitmapcount", ctypes.c_ushort), ("reserved", ctypes.c_ushort), ("commonattr", ctypes.c_uint),
                ("volattr", ctypes.c_uint), ("dirattr", ctypes.c_uint), ("fileattr", ctypes.c_uint),
                ("forkattr", ctypes.c_uint)]
ATTR_CMN_OBJID, ATTR_CMN_PAROBJID, ATTR_DIR_MOUNTSTATUS, FSOPT_REPORT_FULLSIZE = 0x20, 0x80, 0x4, 0x4
def ids(path):
    buf = ctypes.create_string_buffer(64)
    al = attrlist(5, 0, ATTR_CMN_OBJID | ATTR_CMN_PAROBJID, 0, 0, 0, 0)
    ctypes.set_errno(0)
    rc = libc.getattrlist(path, ctypes.byref(al), buf, 64, 0)
    e = ctypes.get_errno() if rc else 0
    if rc:
        print "getattrlist(%s, OBJID|PAROBJID) rc=%d errno=%d (%s)" % (path, rc, e, os.strerror(e))
        bad.append("%s: OBJID|PAROBJID errno %d" % (path, e))
        return None
    _, objno, _, parno, _ = struct.unpack("=IIIII", buf.raw[:20])
    print "%s objid=%d parobjid=%d" % (path, objno, parno)
    return objno, parno
r = ids(root)
ids(child)
if r and r[1] != 1:
    bad.append("the root's parent is %d, not 1" % r[1])
buf = ctypes.create_string_buffer(4096)
al = attrlist(5, 0, 0x020601ab, 0, ATTR_DIR_MOUNTSTATUS, 0, 0)
ctypes.set_errno(0)
rc = libc.getattrlist(root, ctypes.byref(al), buf, 4096, FSOPT_REPORT_FULLSIZE)
e = ctypes.get_errno() if rc else 0
print "getattrlist(%s, Finder's copy request) rc=%d errno=%d" % (root, rc, e)
if rc:
    bad.append("Finder's copy request on the root: errno %d" % e)
if bad:
    print >> sys.stderr, "root-parent: FAIL: " + "; ".join(bad)
    sys.exit(1)
print "root-parent: ok"
