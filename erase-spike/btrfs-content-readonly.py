#!/usr/bin/python
"""Measure exactly two attested fixed guest slices; never open a writer."""
import os
import re
import subprocess
import sys

scratch = __import__('check-boot-scratch')


def identify():
    """USB mass storage with a pinned inquiry model; the nonce binds the run."""
    boot = scratch.boot_disk()
    marker = scratch.marker()
    names = scratch.probe.plist(['/usr/sbin/diskutil', 'list', '-plist'])['WholeDisks']
    candidates = []
    for name in names:
        if name == boot or not re.match(r'^disk[0-9]+\Z', name):
            continue
        info = scratch.probe.plist(['/usr/sbin/diskutil', 'info', '-plist', name])
        print('non-boot enumeration %s bytes=%r protocol=%r model=%r writable=%r' % (
              name, info.get('TotalSize'), info.get('BusProtocol'), info.get('MediaName'),
              info.get('WritableMedia')))
        if (info.get('WholeDisk') is not True or info.get('DeviceNode') != '/dev/' + name or
                info.get('TotalSize') != scratch.SIZE or info.get('BusProtocol') != 'USB' or
                'SCRATCHRO' not in info.get('MediaName', '').upper() or
                info.get('WritableMedia') is not False):
            continue
        fd = os.open('/dev/r' + name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            os.lseek(fd, 32768, os.SEEK_SET)
            sector = os.read(fd, 512)
        finally:
            os.close(fd)
        if sector == marker.ljust(512, '\0'):
            candidates.append((name, scratch.registry_id(name)))
    if len(candidates) != 1:
        sys.exit('expected exactly one non-boot read-only USB scratch disk with this run marker')
    return candidates[0]


def observe(whole, ids, args, expected):
    def identities():
        current = identify()
        if current != whole or any(scratch.registry_id(name) != iid for name, iid in ids):
            sys.exit('scratch identity changed')
    identities()
    result = subprocess.call(['./scout-bin/btrfs-content-readonly'] + list(args))
    identities()
    if result != expected:
        sys.exit('read-only observation exit=%d expected=%d, args=%s' % (result, expected, args))
    if expected != 0:
        print('observed distinct read-only refusal exit=%d for %s' % (result, args[0]))
        sys.stdout.flush()


def main():
    scratch.probe.require_guest()
    whole = identify()
    name, _ = whole
    mounts = set(line.split(' on ', 1)[0] for line in
                 subprocess.check_output(['/sbin/mount']).splitlines() if ' on ' in line)
    slices = []
    for i, (base, pattern) in enumerate(((2048 * 512, 'zero'), (133120 * 512, 'tail')), 1):
        leaf = '%ss%d' % (name, i)
        info = scratch.probe.plist(['/usr/sbin/diskutil', 'info', '-plist', leaf])
        if (info.get('DeviceNode') != '/dev/' + leaf or info.get('ParentWholeDisk') != name or
                info.get('WholeDisk') is not False or info.get('TotalSize') != 64 * 1024 * 1024 or
                info.get('Mounted') is True or info.get('MountPoint') or
                '/dev/' + leaf in mounts or '/dev/r' + leaf in mounts):
            sys.exit('wrong or mounted scratch slice')
        slices.append((leaf, base, pattern))
    ids = [(leaf, scratch.registry_id(leaf)) for leaf, _, _ in slices]
    for leaf, base, pattern in slices:
        for stem in ('/dev/', '/dev/r'):
            node = stem + leaf
            observe(whole, ids, (node, str(base), pattern), 0)
            observe(whole, ids, (node, str(base + 512), pattern), 3)
            other = 'zero' if pattern == 'tail' else 'tail'
            observe(whole, ids, (node, str(base), other), 4)
    print('both aliases on both attested read-only USB slices passed; not an AHCI or writer qualification')


if __name__ == '__main__':
    main()
