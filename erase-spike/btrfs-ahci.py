#!/usr/bin/python
"""Read-only measurements on the same-run AHCI overlay."""
import re
import subprocess
import sys

scratch = __import__('check-boot-scratch')


def attest(large=False):
    if large:
        disk, info = scratch.identify(scratch.marker(), marker_offset=32768, size=384 * 1024 * 1024)
    else:
        disk, info = scratch.identify(scratch.marker(), marker_offset=32768)
    if info.get('WritableMedia') is not True:
        sys.exit('expected the AHCI overlay')
    mounts = set(line.split(' on ', 1)[0] for line in
                 subprocess.check_output(['/sbin/mount']).splitlines())
    names = [disk, disk + 's1', disk + 's2']
    for name, mib in zip(names[1:], (256 if large else 64, 64)):
        info = scratch.probe.plist(['/usr/sbin/diskutil', 'info', '-plist', name])
        if (info.get('DeviceNode') != '/dev/' + name or info.get('ParentWholeDisk') != disk or
                info.get('WholeDisk') is not False or info.get('TotalSize') != mib * 1024 * 1024 or
                info.get('Mounted') is True or info.get('MountPoint') or
                '/dev/' + name in mounts or '/dev/r' + name in mounts):
            sys.exit('wrong or mounted scratch slice')
    ids = [scratch.registry_id(name) for name in names]
    if len(set(int(i, 16) for i in ids)) != 3:
        sys.exit('collapsed fixture identities')
    return names, ids


def main():
    scratch.probe.require_guest()
    with open('scout-bin/ahci.sha256') as stream:
        digest = stream.read()
    if not re.match(r'^[0-9a-f]{64}\Z', digest):
        sys.exit('invalid host baseline')
    names, ids = attest()
    for i, kind in enumerate(('whole', 'zero', 'tail')):
        for prefix in ('/dev/', '/dev/r'):
            node = prefix + names[i]
            for expected, iid in ((0, ids[i]), (3, ids[(i + 1) % 3])):
                if attest() != (names, ids):
                    sys.exit('fixture identity changed before observation')
                status = subprocess.call(['./scout-bin/btrfs-ahci', node, kind, iid, digest, ids[i]])
                if status != expected or attest() != (names, ids):
                    sys.exit('%s expected status %d, got %d or identity changed' %
                             (node, expected, status))
    print('six AHCI reads and six wrong-ID controls passed')


if __name__ == '__main__':
    main()
