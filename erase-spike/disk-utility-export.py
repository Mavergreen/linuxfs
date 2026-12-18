#!/usr/bin/python
"""Wait for GUI Erase and export its slice only from the attested scratch disk."""
import os
import re
import shutil
import subprocess
import sys
import time

scratch = __import__('check-boot-scratch')
probe = scratch.probe
FORMATS = {
    'apfs': '7C3457EF-0000-11AA-AA11-00306543ECAC',
    'ext4': '0FC63DAF-8483-4772-8E79-3D69D8477DE4',
    'ntfs': 'EBD0A0A2-B9E5-4433-87C0-68B6B72699C7',
    'btrfs': '0FC63DAF-8483-4772-8E79-3D69D8477DE4',
    'f2fs': '0FC63DAF-8483-4772-8E79-3D69D8477DE4',
}


def export(fs, receipt):
    probe.require_guest()
    guid = FORMATS[fs]
    with open(receipt) as stream:
        match = re.match(r'^scratch=(disk[0-9]+) registry=(0x[0-9a-f]+) ', stream.readline())
    if not match:
        sys.exit('invalid pre-Erase identity receipt')
    name, registry = match.groups()
    model = 'QEMU HARDDISK LFS' + os.environ['LINUXFS_ERASE_SPIKE_RUN'] + ' Media'
    whole = '/dev/' + name

    def require_same_disk():
        if name == scratch.boot_disk() or scratch.registry_id(name) != registry:
            sys.exit('scratch changed identity during GUI Erase')
        info = probe.plist(['/usr/sbin/diskutil', 'info', '-plist', whole])
        if (info.get('WholeDisk') is not True or info.get('DeviceNode') != whole
                or info.get('MediaName') != model or info.get('TotalSize') != scratch.SIZE
                or info.get('BusProtocol') != 'SATA' or info.get('Internal') is not True
                or info.get('Ejectable') is not False):
            sys.exit('scratch geometry or topology changed during GUI Erase')

    direct = fs == 'btrfs' and os.environ.get('LINUXFS_ERASE_TRANSPORT') == 'direct'
    for _ in range(45):
        require_same_disk()
        try:
            rows = subprocess.check_output(['/usr/sbin/gpt', '-r', 'show', whole]).splitlines()
            matches = [found.group(1) for found in (re.match(r'^\s*\d+\s+\d+\s+(\d+)\s+GPT part - (\S+)\s*$', row)
                                                      for row in rows) if found and found.group(2) == guid]
            if len(matches) == 1:
                device = whole + 's' + matches[0]
                info = probe.plist(['/usr/sbin/diskutil', 'info', '-plist', device])
                if (info.get('ParentWholeDisk') == name and (direct or info.get('VolumeName') == 'SPIKETEST')
                        and info.get('DeviceNode') == device):
                    break
        except subprocess.CalledProcessError as error:
            print('filesystem observation not ready: %s' % error)
        time.sleep(2)
    else:
        probe.layout(whole, 'after timeout')
        sys.exit('no unique expected GPT slice with label SPIKETEST')

    require_same_disk()
    if info.get('MountPoint'):
        subprocess.check_call(['/usr/sbin/diskutil', 'unmount', device])
    require_same_disk()
    if any(probe.layout(whole, 'after direct Erase' if direct else 'after GUI Erase')):
        sys.exit('after-layout capture failed')
    ntfs_disk = fs=='ntfs' and os.environ.get('LINUXFS_ERASE_TRANSPORT') in ('gui','cli')
    start, sectors = (2048,520192) if ntfs_disk else (40,524208)
    if (device != whole+'s1' or len([row for row in rows if 'GPT part -' in row]) != 1 or
            not any(re.match(r'^\s*%d\s+%d\s+1\s+GPT part - '%(start,sectors)+guid+r'\s*$', row) for row in rows)):
        sys.exit('unexpected partition layout')
    dest = os.path.join('erase-spike-out', fs + '.img')
    source_fd = os.open('/dev/r' + device[5:], os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(source_fd, 'rb') as source:
        if direct:
            for pos in (65536, 67108864):
                source.seek(pos)
                block = source.read(4096)
                if len(block) != 4096 or block[64:72] != '_BHRfS_M' or block[299:309] != 'SPIKETEST\0':
                    sys.exit('replacement label missing')
            source.seek(0)
        out_fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0644)
        with os.fdopen(out_fd, 'wb') as out:
            shutil.copyfileobj(source, out, 1024 * 1024)
            os.fchown(out.fileno(), int(os.environ['SUDO_UID']), int(os.environ['SUDO_GID']))
    require_same_disk()
    if os.stat(dest).st_size != sectors*512:
        sys.exit('short or oversized export')
    print('exported matching %s Erase slice: %s (%s, SPIKETEST)' % ('direct' if direct else 'GUI', device, guid))


if __name__ == '__main__':
    export(*sys.argv[1:])
