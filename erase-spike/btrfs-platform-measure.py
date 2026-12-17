#!/usr/bin/python
"""Compare native, read-only measurements for the boot source and fixed test disk."""
import os
import re
import subprocess
import sys

scratch = __import__('check-boot-scratch')
probe = scratch.probe
BINARY = './scout-bin/btrfs-platform-probe'


def observe(*args):
    output = subprocess.check_output([BINARY] + list(args))
    sys.stdout.write(output)
    return [line.split('\t') for line in output.splitlines()]


def aliases(device):
    if not re.match(r'^/dev/disk[0-9]+(s[0-9]+)*\Z', device):
        sys.exit('not a canonical block device path: ' + device)
    return device, '/dev/r' + device[5:]


def main():
    probe.require_guest()
    sector_size = int(os.environ['LINUXFS_BTRFS_SCOUT_SECTOR'])
    if sector_size not in (512, 4096):
        sys.exit('unrecognized test sector size')
    name, info = scratch.identify(scratch.marker(), read_size=sector_size)
    identity = (name, scratch.registry_id(name))
    boot_info = probe.plist(['/usr/sbin/diskutil', 'info', '-plist', '/'])
    root = aliases(boot_info['DeviceNode'])
    test = aliases(info['DeviceNode'])
    if root[0] in test or info['TotalSize'] != scratch.SIZE:
        sys.exit('root or geometry mismatch')
    mounts = observe('mounts')
    if not any(row[0] == 'mount' and row[1] in root and row[2] == '/' for row in mounts):
        sys.exit('root-mounted source not observed')
    if any(row[0] == 'mount' and row[1] in test for row in mounts):
        sys.exit('scratch unexpectedly mounted')
    for path in root:
        observe('node', path)
    geometries = []
    for path in test:
        if scratch.observe_identity(scratch.marker(), read_size=sector_size) != identity:
            sys.exit('fixed scratch changed during observations')
        rows = observe('geometry', path)
        matched = [row[2:] for row in rows if row[:2] == ['geometry', path]]
        if (len(matched) != 1 or int(matched[0][-1]) != info['TotalSize'] or
                int(matched[0][0]) != sector_size or int(matched[0][1]) != sector_size):
            sys.exit('native geometry does not match diskutil and the requested sector size')
        geometries += matched
    if geometries[0] != geometries[1]:
        sys.exit('raw and block aliases do not agree on geometry')
    print('detected mounted root source and unmounted fixed scratch; raw/block geometry matches diskutil')
    whole = boot_info['ParentWholeDisk']
    if not re.match(r'^disk[0-9]+\Z', whole):
        sys.exit('unrecognized boot parent')
    subprocess.check_call(['./scout-bin/btrfs-platform-overlap', root[0][5:], whole, test[0][5:]])
    if scratch.observe_identity(scratch.marker(), read_size=sector_size) != identity:
        sys.exit('fixed scratch changed before read-only lock test')
    subprocess.check_call(['./scout-bin/btrfs-platform-overlap', '--lock', test[1], test[0]])
    if scratch.observe_identity(scratch.marker(), read_size=sector_size) != identity:
        sys.exit('fixed scratch changed during read-only lock test')


if __name__ == '__main__':
    main()
