# platform: macOS-only -- DiskArbitration through ctypes, by /usr/bin/python (10.9's 2.7)
# usage: python da-rename.py DISK NAME   (diskN or diskNsM; renames its mounted volume as Finder does, by DADiskRename: diskutil rename takes no
#        accented name for another vendor's filesystem. Exit 0 renamed, 1 refused, with DiskArbitration's status, or no answer in 30 s)
import ctypes, sys
cf = ctypes.CDLL('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation')
da = ctypes.CDLL('/System/Library/Frameworks/DiskArbitration.framework/DiskArbitration')
P = ctypes.c_void_p
for lib, name, res, args in ((cf, 'CFStringCreateWithCString', P, [P, ctypes.c_char_p, ctypes.c_uint32]), (cf, 'CFRunLoopGetCurrent', P, []),
                             (cf, 'CFRunLoopRunInMode', ctypes.c_int32, [P, ctypes.c_double, ctypes.c_ubyte]), (cf, 'CFRunLoopStop', None, [P]),
                             (da, 'DASessionCreate', P, [P]), (da, 'DADiskCreateFromBSDName', P, [P, P, ctypes.c_char_p]),
                             (da, 'DASessionScheduleWithRunLoop', None, [P, P, P]), (da, 'DADissenterGetStatus', ctypes.c_uint32, [P])):
    f = getattr(lib, name)
    f.restype, f.argtypes = res, args
Done = ctypes.CFUNCTYPE(None, P, P, P)
da.DADiskRename.restype, da.DADiskRename.argtypes = None, [P, P, ctypes.c_uint32, Done, P]
answer = []

def done(disk, dissenter, context):
    answer.append(da.DADissenterGetStatus(dissenter) if dissenter else 0)
    cf.CFRunLoopStop(cf.CFRunLoopGetCurrent())

mode = P.in_dll(cf, 'kCFRunLoopDefaultMode')
session = da.DASessionCreate(None)
disk = da.DADiskCreateFromBSDName(None, session, sys.argv[1])
da.DASessionScheduleWithRunLoop(session, cf.CFRunLoopGetCurrent(), mode)
callback = Done(done)
da.DADiskRename(disk, cf.CFStringCreateWithCString(None, sys.argv[2], 0x08000100), 0, callback, None)
cf.CFRunLoopRunInMode(mode, 30.0, 0)
if answer != [0]:
    print 'da-rename: %s' % (answer and 'refused, 0x%x' % answer[0] or 'no answer in 30 s')
    sys.exit(1)
print 'da-rename: renamed'
