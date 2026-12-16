#!/usr/bin/python
# Disk Arbitration characterization only. No Erase or device write command.
import ctypes as c
import os
import signal
import subprocess
import sys
import time

probe = __import__('image-device')
check = __import__('check-claim')


def bind(lib, name, result, *args):
    function = getattr(lib, name)
    function.restype = result
    function.argtypes = args
    return function


def run(image, receipt):
    probe.require_guest()
    device = probe.verified_device(image, receipt)
    da = c.CDLL('/System/Library/Frameworks/DiskArbitration.framework/DiskArbitration')
    cf = c.CDLL('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation')
    p = c.c_void_p
    uint = c.c_uint32
    answer = c.CFUNCTYPE(None, p, p, p)
    release = c.CFUNCTYPE(p, p, p)
    session_create = bind(da, 'DASessionCreate', p, p)
    get_loop = bind(cf, 'CFRunLoopGetCurrent', p)
    schedule = bind(da, 'DASessionScheduleWithRunLoop', None, p, p, p)
    disk_create = bind(da, 'DADiskCreateFromBSDName', p, p, p, c.c_char_p)
    claim = bind(da, 'DADiskClaim', None, p, uint, release, p, answer, p)
    dissenter = bind(da, 'DADissenterCreate', p, p, uint, p)
    status = bind(da, 'DADissenterGetStatus', uint, p)
    is_claimed = bind(da, 'DADiskIsClaimed', c.c_ubyte, p)
    unclaim = bind(da, 'DADiskUnclaim', None, p)
    pump = bind(cf, 'CFRunLoopRunInMode', c.c_int32, p, c.c_double, c.c_ubyte)
    mode = p.in_dll(cf, 'kCFRunLoopDefaultMode')
    session = session_create(None)
    if not session:
        sys.exit('DASessionCreate failed')
    schedule(session, get_loop(), mode)
    disk = disk_create(None, session, device)
    if not disk:
        sys.exit('DADiskCreateFromBSDName failed')
    result = []

    @answer
    def complete(disk, error, context):
        result.append(status(error) if error else 0)

    @release
    def refuse(disk, context):
        print('Disk Arbitration asked for claim release; denying')
        sys.stdout.flush()
        return dissenter(None, 0xf8da0002, None)  # kDAReturnBusy

    print('Disk Arbitration is claimed before request: %s' % bool(is_claimed(disk)))
    claim(disk, 0, refuse, None, complete, None)
    end = time.time() + 10
    while not result and time.time() < end:
        pump(mode, 0.1, 0)
    if not result:
        sys.exit('Disk Arbitration claim callback timed out')
    if result[0]:
        sys.exit('Disk Arbitration claim denied: %#010x' % result[0])
    print('Disk Arbitration claim acquired')
    sys.stdout.flush()
    try:
        if probe.verified_device(image, receipt) != device:
            sys.exit('association changed while acquiring claim')
        code = 'import sys; __import__("check-claim").check(*sys.argv[1:])'
        child = subprocess.Popen([sys.executable, '-B', '-E', '-c', code, image, receipt],
                                 cwd=os.path.dirname(os.path.abspath(__file__)))
        end = time.time() + 30
        while child.poll() is None and time.time() < end:
            pump(mode, 0.1, 0)
        if child.poll() is None:
            os.kill(child.pid, signal.SIGKILL)
            child.wait()
            sys.exit('claim observation timed out')
        return child.returncode
    finally:
        unclaim(disk)


if __name__ == '__main__':
    sys.exit(run(*sys.argv[1:]))
