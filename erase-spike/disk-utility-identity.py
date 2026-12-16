#!/usr/bin/python
"""Verify the fixed GUI scratch identity without printing its credential."""
import os
import sys

scratch = __import__('check-boot-scratch')


def identity():
    scratch.probe.require_guest()
    name, info = scratch.identify(scratch.marker(), marker_offset=32768)
    expected_media = 'QEMU HARDDISK LFS' + os.environ['LINUXFS_ERASE_SPIKE_RUN'] + ' Media'
    if info['MediaName'] != expected_media or info.get('Content') != 'GUID_partition_scheme':
        sys.exit('scratch does not have the expected unique model and GPT scheme')
    return 'scratch=%s registry=%s bytes=%s media=%s boot=%s content=%s' % (
        name, scratch.registry_id(name), info['TotalSize'], info['MediaName'], scratch.boot_disk(), info['Content'])


if __name__ == '__main__':
    if len(sys.argv) == 2:
        # The LaunchServices app does not inherit the SSH job environment. The
        # boot/attestation gate validates this run ID before opening its receipt.
        run = sys.argv[1]
        fd = os.open(scratch.probe.guest_marker(run), os.O_RDONLY | os.O_NOFOLLOW)
        with os.fdopen(fd) as stream:
            os.environ['LINUXFS_ERASE_SPIKE_NONCE'] = stream.read(65)
        os.environ['LINUXFS_ERASE_SPIKE_RUN'] = run
    elif len(sys.argv) != 1:
        sys.exit('usage: disk-utility-identity.py [RUN-ATTEMPT]')
    print(identity())
