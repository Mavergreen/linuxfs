#!/usr/bin/python
"""Verify the fixed GUI scratch identity without printing its credential."""
import os
import sys
import hashlib
import fcntl
import struct
import re
import subprocess

scratch = __import__('check-boot-scratch')


def identity(volume=None, report=False):
    scratch.probe.require_guest()
    name, info = scratch.identify(scratch.marker(), marker_offset=18432)
    expected_media = 'QEMU HARDDISK LFS' + os.environ['LINUXFS_ERASE_SPIKE_RUN'] + ' Media'
    if info['MediaName'] != expected_media or info.get('Content') != 'GUID_partition_scheme':
        sys.exit('scratch does not have the expected unique model and GPT scheme')
    run = os.environ['LINUXFS_ERASE_SPIKE_RUN']
    fd = os.open('/var/db/linuxfs-prior-'+run, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd) as receipt:
        mode, digest = receipt.read().split()
    if os.environ.get('LINUXFS_GUI_ERASE_MODE', mode) != mode:
        sys.exit('wrong format')
    if volume is not None and (digest != 'blank') != volume:
        sys.exit('wrong erase scope')
    if volume:
        guid = 'EBD0A0A2-B9E5-4433-87C0-68B6B72699C7' if mode=='ntfs' else '0FC63DAF-8483-4772-8E79-3D69D8477DE4'
        if mode=='apfs':
            guid='7C3457EF-0000-11AA-AA11-00306543ECAC'
        rows = subprocess.check_output(['/usr/sbin/gpt', '-r', 'show', '/dev/' + name]).splitlines()
        parts = [row for row in rows if 'GPT part -' in row]
        if len(parts) != 1 or not re.match(r'^\s*40\s+524208\s+1\s+GPT part - '+guid+r'\s*$',parts[0]):
            sys.exit('unexpected previous GPT')
        device = '/dev/' + name + 's1'
        registry = scratch.registry_id(name+'s1')
        leaf = scratch.probe.plist(['/usr/sbin/diskutil','info','-plist',device])
        if report:
            print([(key,leaf.get(key)) for key in ('ParentWholeDisk','DeviceNode','TotalSize','VolumeName','MountPoint','WholeDisk','ReadOnlyVolume')])
        mounted_ntfs = mode=='ntfs' and leaf.get('MountPoint') and leaf.get('VolumeName')=='PREVIOUS'
        if (leaf.get('ParentWholeDisk') != name or leaf.get('DeviceNode') != device or
                (not mounted_ntfs and leaf.get('TotalSize') != 268394496) or
                leaf.get('VolumeName') not in (None,'','PREVIOUS') or
                (leaf.get('MountPoint') and not mounted_ntfs)):
            sys.exit('unexpected previous volume')
        current = hashlib.sha256()
        fd = os.open('/dev/r'+name+'s1', os.O_RDONLY | os.O_NOFOLLOW)
        try:
            if mode=='ntfs':
                block, = struct.unpack('=I',fcntl.ioctl(fd,0x40046418,b'\0'*4))
                count, = struct.unpack('=Q',fcntl.ioctl(fd,0x40086419,b'\0'*8))
                if report:
                    print('DKIOCGETBLOCKSIZE=%s DKIOCGETBLOCKCOUNT=%s' % (block,count))
                if (block,count)!=(512,524208):
                    sys.exit('unexpected physical partition size')
            remaining = 268394496
            while remaining:
                n = min(remaining,131072)
                buf = os.read(fd,n)
                if len(buf)!=n:
                    sys.exit('short fixture read')
                current.update(buf)
                remaining -= n
        finally:
            os.close(fd)
        if current.hexdigest()!=digest:
            sys.exit('unexpected previous contents')
        now = scratch.probe.plist(['/usr/sbin/diskutil','info','-plist',device])
        if (registry != scratch.registry_id(name+'s1') or
                any(leaf.get(k)!=now.get(k) for k in ('ParentWholeDisk','DeviceNode','TotalSize','MountPoint','VolumeName'))):
            sys.exit('prior slice changed during digest verification')
    return 'scratch=%s registry=%s bytes=%s media=%s boot=%s content=%s' % (
        name, scratch.registry_id(name), info['TotalSize'], info['MediaName'], scratch.boot_disk(), info['Content'])


if __name__ == '__main__':
    volume = True if len(sys.argv)==3 and sys.argv[2] in ('volume','measure') else False if len(sys.argv)==3 and sys.argv[2]=='blank' else None
    if len(sys.argv)==2 or volume is not None:
        # The LaunchServices app does not inherit the SSH job environment. The
        # boot/attestation gate validates this run ID before opening its receipt.
        run = sys.argv[1]
        fd = os.open(scratch.probe.guest_marker(run), os.O_RDONLY | os.O_NOFOLLOW)
        with os.fdopen(fd) as stream:
            os.environ['LINUXFS_ERASE_SPIKE_NONCE'] = stream.read(65)
        os.environ['LINUXFS_ERASE_SPIKE_RUN'] = run
    elif len(sys.argv) != 1:
        sys.exit('usage: disk-utility-identity.py [RUN-ATTEMPT]')
    print(identity(volume, len(sys.argv)==3 and sys.argv[2]=='measure'))
