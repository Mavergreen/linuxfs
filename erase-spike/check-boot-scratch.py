#!/usr/bin/python
"""Inspect, open and try to eject the uniquely marked boot-attached scratch disk. Never erase."""
import os
import re
import subprocess
import sys
import tempfile

probe = __import__('image-device')
SIZE = 256 * 1024 * 1024


def boot_disk():
    return probe.plist(['/usr/sbin/diskutil', 'info', '-plist', '/'])['ParentWholeDisk']


def marker():
    return 'linuxfs-scratch:' + os.environ['LINUXFS_ERASE_SPIKE_NONCE']


def identify(marker, marker_offset=4096, read_size=512, size=SIZE):
    if read_size not in (512, 4096) or marker_offset % read_size:
        raise ValueError('invalid scratch marker read alignment')
    boot = boot_disk()
    names = probe.plist(['/usr/sbin/diskutil', 'list', '-plist'])['WholeDisks']
    candidates = []
    for name in names:
        if name == boot or not re.match(r'^disk[0-9]+\Z', name):
            continue
        info = probe.plist(['/usr/sbin/diskutil', 'info', '-plist', name])
        if (info.get('WholeDisk') is not True or info.get('DeviceNode') != '/dev/' + name
                or not info.get('MediaName', '').startswith('QEMU HARDDISK')
                or info.get('BusProtocol') != 'SATA' or info.get('Internal') is not True
                or info.get('Ejectable') is not False or info.get('TotalSize') != size):
            continue
        raw = '/dev/r' + name
        fd = os.open(raw, os.O_RDONLY | os.O_NOFOLLOW)
        try:
            os.lseek(fd, marker_offset, os.SEEK_SET)
            sector = os.read(fd, read_size)
        finally:
            os.close(fd)
        if len(sector) == read_size and sector[:len(marker)] == marker:
            candidates.append((name, info))
    if len(candidates) != 1:
        raise ValueError('expected exactly one boot-attached scratch disk; got %d' % len(candidates))
    return candidates[0]


def registry_id(name):
    output = subprocess.check_output(['/usr/sbin/ioreg', '-r', '-c', 'IOMedia', '-d', '1', '-l', '-w', '0'])
    entries = re.split(r'(?m)^\+-o ', output)
    matches = [re.search(r'<class IOMedia, id (0x[0-9a-f]+),', entry) for entry in entries
               if re.search(r'^\s*"BSD Name" = "%s"\s*$' % name, entry, re.M)]
    if len(matches) != 1 or not matches[0]:
        raise ValueError('missing unique IOMedia registry identity for ' + name)
    return matches[0].group(1)


def observe_identity(marker, marker_offset=4096, read_size=512):
    name, _ = identify(marker, marker_offset=marker_offset, read_size=read_size)
    return name, registry_id(name)


def exclusive(name):
    flags = os.O_RDWR | os.O_EXLOCK | os.O_NONBLOCK | os.O_NOFOLLOW
    os.close(os.open('/dev/r' + name, flags))
    print('exclusive raw open succeeded (no writes)')


def attach_alternate(contents, marker_offset=4096):
    directory = tempfile.mkdtemp(prefix='linuxfs-boot-scratch-alt-', dir='/var/tmp')
    image, receipt = [os.path.join(directory, name) for name in ('alternate.raw', 'attach.plist')]
    with open(image, 'wb') as stream:
        stream.truncate(SIZE)
        stream.seek(marker_offset)
        stream.write(contents)
    with open(receipt, 'w') as stream:
        subprocess.check_call(['/usr/bin/hdiutil', 'attach', '-nomount', '-imagekey',
                               'diskimage-class=CRawDiskImage', '-plist', image], stdout=stream)
    return image, receipt


def main():
    probe.require_guest()
    token = marker()
    try:
        identify('not-the-scratch-marker')
    except ValueError:
        print('wrong image marker rejected')
    else:
        sys.exit('wrong image marker unexpectedly accepted')
    name, info = identify(token)
    print('verified scratch: %s; %s; %d bytes; internal=%s; ejectable=%s' %
          (name, info.get('BusProtocol'), SIZE, info.get('Internal'), info.get('Ejectable')))
    sys.stdout.flush()
    identity = (name, registry_id(name))
    print('initial BSD name and IOMedia ID: %s %s' % identity)
    exclusive(name)
    for command in (['/usr/sbin/diskutil', 'eject', '/dev/' + name],
                    ['/usr/bin/hdiutil', 'detach', '/dev/' + name]):
        rc = probe.report(' '.join(command[:2]), command)
        try:
            after = observe_identity(token)
        except ValueError as error:
            sys.exit('scratch media no longer observable after %s (exit %s): %s' % (command[1], rc, error))
        print('after %s (exit %s), BSD name and IOMedia ID: %s %s' % ((command[1], rc) + after))
        if after != identity:
            sys.exit('eject/detach changed scratch IOMedia identity')
        exclusive(name)
    attach_alternate('not-the-scratch-marker')
    if observe_identity(token) != identity:
        sys.exit('attachment changed scratch identity')
    exclusive(name)
    print('scratch identity survived eject, detach and alternate image attach')


if __name__ == '__main__':
    main()
