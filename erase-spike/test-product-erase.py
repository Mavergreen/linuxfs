#!/usr/bin/python
"""Format only the approved fixed scratch target, then export its verified slice."""
import os
import re
import shutil
import subprocess
import sys

probe = __import__('image-device')
scratch = __import__('check-boot-scratch')
writer = __import__('boot-writer')
FORMATS = {
    'ext4': ('ext4', '0FC63DAF-8483-4772-8E79-3D69D8477DE4'),
    'ntfs': ('NTFS-linuxfs', 'EBD0A0A2-B9E5-4433-87C0-68B6B72699C7'),
}


def run(fs):
    probe.require_guest()
    if fs not in FORMATS:
        sys.exit('unexpected format')
    personality, guid = FORMATS[fs]
    expected = scratch.observe_identity(scratch.marker())
    name, registry = expected
    whole = '/dev/' + name
    if any(probe.layout(whole, 'before')):
        sys.exit('before-layout capture failed')

    def erase(target):
        return probe.report('product diskutil eraseDisk', ['/usr/sbin/diskutil', 'eraseDisk',
                            personality, 'SPIKETEST', 'GPT', '/dev/' + target])

    result = writer.authorize(expected, erase)
    if scratch.boot_disk() == name or scratch.registry_id(name) != registry:
        sys.exit('scratch identity changed after Erase')
    if any(probe.layout(whole, 'after')):
        sys.exit('after-layout capture failed')
    if result:
        sys.exit('product Erase failed: %d' % result)

    rows = subprocess.check_output(['/usr/sbin/gpt', '-r', 'show', whole]).splitlines()
    matches = [m for m in (re.match(r'^\s*(\d+)\s+(\d+)\s+(\d+)\s+GPT part - (\S+)\s*$', r)
                           for r in rows) if m and m.group(4) == guid]
    if len(matches) != 1:
        sys.exit('missing unique expected GPT slice: ' + guid)
    device = '%ss%s' % (whole, matches[0].group(3))
    info = probe.plist(['/usr/sbin/diskutil', 'info', '-plist', device])
    if (info.get('ParentWholeDisk') != name or info.get('VolumeName') != 'SPIKETEST'
            or scratch.registry_id(name) != registry):
        sys.exit('unexpected formatted volume identity or label: ' + device)
    if info.get('MountPoint'):
        subprocess.check_call(['/usr/sbin/diskutil', 'unmount', device])
    dest = os.path.join('erase-spike-out', fs + '.img')
    fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0644)
    with os.fdopen(fd, 'wb') as out:
        with open(device.replace('/dev/disk', '/dev/rdisk', 1), 'rb') as source:
            shutil.copyfileobj(source, out, 1024 * 1024)
        os.fchown(out.fileno(), int(os.environ['SUDO_UID']), int(os.environ['SUDO_GID']))
    print('exported the unmounted formatted slice: ' + device)


if __name__ == '__main__':
    run(*sys.argv[1:])
