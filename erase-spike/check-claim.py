#!/usr/bin/python
# Characterization only: no commands in this probe write device contents.
import os
import subprocess
import sys
import tempfile

probe = __import__('image-device')


def refused(command):
    rc = subprocess.call(command)
    print('%s: exit %d' % (' '.join(command), rc))
    return rc != 0


def check(image, receipt):
    device = probe.verified_device(image, receipt)
    raw = device.replace('/dev/disk', '/dev/rdisk', 1)
    try:
        fd = os.open(raw, os.O_RDWR | os.O_EXLOCK | os.O_NONBLOCK)
    except OSError as error:
        sys.exit('exclusive open failed: %s' % error)
    else:
        os.close(fd)
        print('raw exclusive open succeeded (no writes)')
    sys.stdout.flush()
    if not refused(['/usr/sbin/diskutil', 'eject', device]):
        sys.exit('guard failed: diskutil eject succeeded')
    if probe.verified_device(image, receipt) != device:
        sys.exit('device changed after eject attempt')
    if not refused(['/usr/bin/hdiutil', 'detach', device]):
        sys.exit('guard failed: hdiutil detach succeeded')
    if probe.verified_device(image, receipt) != device:
        sys.exit('device changed after detach attempt')
    print('verified association survived both eject attempts')


def run(mode):
    probe.require_guest()
    scratch = tempfile.mkdtemp(prefix='linuxfs-claim-', dir='/var/tmp')
    image, receipt = [os.path.join(scratch, name) for name in ('target.raw', 'attach.plist')]
    with open(image, 'wb') as stream:
        stream.truncate(32 * 1024 * 1024)
    with open(receipt, 'w') as stream:
        subprocess.check_call(['/usr/bin/hdiutil', 'attach', '-nomount', '-imagekey',
                               'diskimage-class=CRawDiskImage', '-plist', image], stdout=stream)
    if mode == 'baseline':
        check(image, receipt)
    else:
        subprocess.check_call([sys.executable, '-E', os.path.join(os.path.dirname(__file__), 'claim-probe.py'),
                               image, receipt])


if __name__ == '__main__':
    if sys.argv[1:] == ['baseline'] or sys.argv[1:] == ['claim']:
        run(sys.argv[1])
    else:
        sys.exit('usage: check-claim.py baseline|claim')
