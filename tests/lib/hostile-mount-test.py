#!/usr/bin/env python3
# platform: host-agnostic -- classifier and artifact fixtures need no mount
"""Small negative controls for the mounted hostile-image result classifier."""
import importlib.util
import os
import pathlib
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True

module = pathlib.Path(__file__).with_name('hostile-mount.py')
spec = importlib.util.spec_from_file_location('hostile_mount', module)
mount = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mount)

cases = [
    ('mounted and read', dict(code=0, mounted=True, listed=True, timed_out=False,
                              clean=True, output=b''), True),
    ('successful listing contradicts daemon refusal text',
     dict(code=0, mounted=True, listed=True, timed_out=False, clean=True,
          output=b"can't mount disk: Invalid argument\n"), False),
    ('unmeasured bare EINVAL refusal', dict(code=1, mounted=False, listed=False, timed_out=False,
                                            clean=True, output=b"can't mount disk: Invalid argument\n"), False),
    ('silent refusal', dict(code=1, mounted=False, listed=False, timed_out=False,
                            clean=True, output=b''), False),
    ('unrelated boot noise', dict(code=1, mounted=False, listed=False, timed_out=False,
                                  clean=True, output=b'Linux version 6.18\n'), False),
    ('no mount and success', dict(code=0, mounted=False, listed=False, timed_out=False,
                                 clean=True, output=b''), False),
    ('signal', dict(code=-11, mounted=False, listed=False, timed_out=False,
                    clean=True, output=b''), False),
    ('timeout', dict(code=0, mounted=True, listed=True, timed_out=True,
                     clean=True, output=b''), False),
    ('image write', dict(code=0, mounted=True, listed=True, timed_out=False,
                         clean=False, output=b''), False),
    ('sanitizer', dict(code=0, mounted=True, listed=True, timed_out=False,
                       clean=True, output=b'AddressSanitizer: failure'), False),
    ('unreadable mount', dict(code=0, mounted=True, listed=False, timed_out=False,
                              clean=True, output=b''), False),
    ('unmeasured transient EINVAL refusal', dict(code=1, mounted=True, listed=False,
             timed_out=False, clean=True, output=b"can't mount disk: Invalid argument\n",
             disconnected=True, listing_status=2,
             listing_output=b"ls: cannot access '/tmp/hostile-mnt-example': Transport endpoint is not connected\n",
             mountpoint=pathlib.Path('/tmp/hostile-mnt-example')), False),
    ('listed then refused', dict(code=1, mounted=True, listed=False, timed_out=False,
             clean=True, output=b"can't mount disk: Invalid argument\n", read_ok=True), False),
    ('unrelated listing error before refusal', dict(code=1, mounted=True, listed=False,
             timed_out=False, clean=True, output=b"can't mount disk: Invalid argument\n"
             b"ls: cannot access '/tmp/hostile-mnt-example': Permission denied\n"), False),
]
ext4_checksum_refusal = (b'[    0.075314] Run /init as init process\n'
                         b'EXT4-fs (vda): ext4_check_descriptors: Checksum for group 15 failed (63931!=62325)\n'
                         b'EXT4-fs (vda): failed to initialize system zone (-117)\n'
                         b'EXT4-fs (vda): mount failed\n'
                         b"can't mount disk: Structure needs cleaning\n"
                         b'[    0.092176] reboot: Restarting system\n')
base_refusal = dict(code=1, mounted=False, listed=False, timed_out=False,
                    clean=True, fs='ext4')
disconnected_refusal = (ext4_checksum_refusal +
                        b"ls: cannot access '/tmp/hostile-mnt-example': Transport endpoint is not connected\n")
auto_detached_refusal = (disconnected_refusal +
                         b'fusermount3: failed to unmount /tmp/hostile-mnt-example: Invalid argument\n\n'
                         b'unmount returned nonzero\n')
already_unmounted_refusal = (disconnected_refusal +
                             b'umount: /tmp/hostile-mnt-example: not mounted.\n')
mountpoint = pathlib.Path('/tmp/hostile-mnt-example')
enotconn = b"ls: cannot access '/tmp/hostile-mnt-example': Transport endpoint is not connected\n"
already_unmounted = b'umount: /tmp/hostile-mnt-example: not mounted.\n'
cases.extend([
    ('measured ext4 checksum refusal', dict(base_refusal, output=ext4_checksum_refusal), True),
    ('transient ext4 checksum refusal with exact disconnected listing',
     dict(base_refusal, mounted=True, disconnected=True, output=ext4_checksum_refusal,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), True),
    ('ext4 daemon auto-detach text after EUCLEAN with verified disconnect',
     dict(base_refusal, mounted=True, disconnected=True,
          output=ext4_checksum_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), True),
    ('ext4 daemon auto-detach wrong mountpoint',
     dict(base_refusal, mounted=True, disconnected=True,
          output=ext4_checksum_refusal + b'umount: /tmp/hostile-mnt-other: not mounted.\n',
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), False),
    ('ext4 daemon auto-detach after successful read',
     dict(base_refusal, mounted=True, disconnected=True, read_ok=True,
          output=ext4_checksum_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), False),
    ('transient ext4 checksum refusal with auto-detached unmount race',
     dict(base_refusal, mounted=True, disconnected=True, output=ext4_checksum_refusal,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint,
          cleanup_output=b'fusermount3: failed to unmount /tmp/hostile-mnt-example: Invalid argument\n',
          cleanup_code=1), True),
    ('transient ext4 checksum refusal with already-unmounted cleanup',
     dict(base_refusal, mounted=True, disconnected=True, output=ext4_checksum_refusal,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint,
          cleanup_output=already_unmounted, cleanup_code=0), True),
    ('structured ext4 refusal with separately verified auto-detach cleanup',
     dict(base_refusal, mounted=True, disconnected=True, output=ext4_checksum_refusal,
          listing_output=enotconn, listing_status=2, cleanup_output=already_unmounted,
          cleanup_code=0, mountpoint=mountpoint), True),
    ('structured refusal rejects wrong cleanup path',
     dict(base_refusal, mounted=True, disconnected=True, output=ext4_checksum_refusal,
          listing_output=enotconn, listing_status=2,
          cleanup_output=b'umount: /tmp/hostile-mnt-other: not mounted.\n',
          cleanup_code=0, mountpoint=mountpoint), False),
    ('structured refusal rejects cleanup permission error',
     dict(base_refusal, mounted=True, disconnected=True, output=ext4_checksum_refusal,
          listing_output=enotconn, listing_status=2,
          cleanup_output=b'umount: /tmp/hostile-mnt-example: Permission denied\n',
          cleanup_code=1, mountpoint=mountpoint), False),
    ('structured refusal rejects signaled cleanup despite matching text',
     dict(base_refusal, mounted=True, disconnected=True, output=ext4_checksum_refusal,
          listing_output=enotconn, listing_status=2,
          cleanup_output=b'fusermount3: failed to unmount /tmp/hostile-mnt-example: Invalid argument\n',
          cleanup_code=-9, mountpoint=mountpoint), False),
    ('structured refusal rejects surviving mount or image write',
     dict(base_refusal, mounted=True, disconnected=True, clean=False,
          output=ext4_checksum_refusal, listing_output=enotconn, listing_status=2,
          cleanup_output=already_unmounted, cleanup_code=0, mountpoint=mountpoint), False),
    ('structured refusal rejects successful listing before disconnect',
     dict(base_refusal, mounted=True, disconnected=True, read_ok=True,
          output=ext4_checksum_refusal, listing_output=enotconn, listing_status=2,
          mountpoint=mountpoint), False),
    ('structured refusal rejects unverified listing path',
     dict(base_refusal, mounted=True, disconnected=True, output=ext4_checksum_refusal,
          listing_output=b"ls: cannot access '/tmp/hostile-mnt-other': Transport endpoint is not connected\n",
          listing_status=2, mountpoint=mountpoint), False),
    ('transient ext4 checksum refusal with wrong already-unmounted path',
     dict(base_refusal, mounted=True, disconnected=True,
          output=disconnected_refusal + b'umount: /tmp/hostile-mnt-other: not mounted.\n'), False),
    ('transient ext4 checksum refusal with cleanup permission denial',
     dict(base_refusal, mounted=True, disconnected=True,
          output=disconnected_refusal +
          b'umount: /tmp/hostile-mnt-example: Permission denied\n'), False),
    ('transient ext4 checksum refusal with already-unmounted text but mount left',
     dict(base_refusal, mounted=True, disconnected=True, clean=False,
          output=already_unmounted_refusal), False),
    ('transient ext4 checksum refusal with mount left behind',
     dict(base_refusal, mounted=True, disconnected=True, clean=False,
          output=auto_detached_refusal), False),
    ('transient ext4 checksum refusal with unrelated unmount error',
     dict(base_refusal, mounted=True, disconnected=True,
          output=disconnected_refusal +
          b'fusermount3: failed to unmount /tmp/hostile-mnt-example: Permission denied\n\n'
          b'unmount returned nonzero\n'), False),
    ('transient ext4 checksum refusal with another unmount path',
     dict(base_refusal, mounted=True, disconnected=True,
          output=disconnected_refusal +
          b'fusermount3: failed to unmount /tmp/hostile-mnt-other: Invalid argument\n\n'
          b'unmount returned nonzero\n'), False),
    ('transient ext4 checksum refusal after successful listing',
     dict(base_refusal, mounted=True, disconnected=True, read_ok=True,
          output=disconnected_refusal), False),
    ('transient ext4 checksum refusal without verified disconnect',
     dict(base_refusal, mounted=True, output=disconnected_refusal), False),
    ('transient ext4 checksum refusal with permission denial',
     dict(base_refusal, mounted=True, disconnected=True,
          output=ext4_checksum_refusal +
          b"ls: cannot access '/tmp/hostile-mnt-example': Permission denied\n"), False),
    ('EUCLEAN from another parser', dict(base_refusal, fs='xfs', output=ext4_checksum_refusal), False),
    ('EUCLEAN without checksum cause', dict(base_refusal,
          output=b"can't mount disk: Structure needs cleaning\n"), False),
    ('EUCLEAN with unrelated denial', dict(base_refusal,
          output=b'Permission denied\n' + ext4_checksum_refusal), False),
    ('EUCLEAN after timestamped denial', dict(base_refusal,
          output=b'[    0.070000] Permission denied\n' + ext4_checksum_refusal), False),
    ('EUCLEAN after kernel warning', dict(base_refusal,
          output=b'[    0.070000] WARNING: CPU: 0 PID: 1 at fs/ext4/super.c\n' + ext4_checksum_refusal), False),
    ('EUCLEAN after kernel BUG', dict(base_refusal,
          output=b'[    0.070000] BUG: invalid page state\n' + ext4_checksum_refusal), False),
    ('EUCLEAN after kernel Oops', dict(base_refusal,
          output=b'[    0.070000] Oops: 0000\n' + ext4_checksum_refusal), False),
    ('EUCLEAN after KASAN report', dict(base_refusal,
          output=b'[    0.070000] KASAN: slab-out-of-bounds in ext4_fill_super\n' + ext4_checksum_refusal), False),
    ('EUCLEAN after UBSAN report', dict(base_refusal,
          output=b'[    0.070000] UBSAN: shift-out-of-bounds in ext4_fill_super\n' + ext4_checksum_refusal), False),
    ('EUCLEAN with unrelated trailing error', dict(base_refusal,
          output=ext4_checksum_refusal + b'unrelated failure\n'), False),
])
apfs_super_refusal = (b'[    0.104175] Run /init as init process\n'
                      b'[    0.110412] APFS (vda:0): inconsistent volume superblock '
                      b'(apfs_map_volume_super_bno:554)\n'
                      b"can't mount disk: Not a data message\n"
                      b'[    0.110903] reboot: Restarting system\n')
apfs_disconnect = (apfs_super_refusal +
                   b"ls: cannot access '/tmp/hostile-mnt-example': Transport endpoint is not connected\n"
                   b'fusermount3: failed to unmount /tmp/hostile-mnt-example: Invalid argument\n\n'
                   b'unmount returned nonzero\n')
apfs_state = dict(code=1, mounted=False, listed=False, timed_out=False,
                  clean=True, fs='apfs')
cases.extend([
    ('measured APFS volume-superblock refusal',
     dict(apfs_state, output=apfs_super_refusal), True),
    ('transient APFS volume-superblock refusal with auto-detach',
     dict(apfs_state, mounted=True, disconnected=True, output=apfs_super_refusal,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint,
          cleanup_output=b'fusermount3: failed to unmount /tmp/hostile-mnt-example: Invalid argument\n',
          cleanup_code=1), True),
    ('APFS daemon auto-detach text after ENODATA with verified disconnect',
     dict(apfs_state, mounted=True, disconnected=True,
          output=apfs_super_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), True),
    ('APFS daemon auto-detach wrong mountpoint',
     dict(apfs_state, mounted=True, disconnected=True,
          output=apfs_super_refusal + b'umount: /tmp/hostile-mnt-other: not mounted.\n',
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), False),
    ('APFS daemon auto-detach permission error',
     dict(apfs_state, mounted=True, disconnected=True,
          output=apfs_super_refusal + b'umount: /tmp/hostile-mnt-example: Permission denied\n',
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), False),
    ('APFS daemon auto-detach after successful listing',
     dict(apfs_state, mounted=True, disconnected=True, read_ok=True,
          output=apfs_super_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), False),
    ('APFS daemon auto-detach while mount or image changed',
     dict(apfs_state, mounted=True, disconnected=True, clean=False,
          output=apfs_super_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), False),
    ('APFS refusal with successful listing',
     dict(apfs_state, mounted=True, disconnected=True, read_ok=True,
          output=apfs_disconnect), False),
    ('APFS refusal from another parser',
     dict(apfs_state, fs='ext4', output=apfs_super_refusal), False),
    ('APFS refusal without exact volume-superblock cause',
     dict(apfs_state, output=b"can't mount disk: Not a data message\n"), False),
    ('APFS refusal with permission-denied cleanup',
     dict(apfs_state, mounted=True, disconnected=True,
          output=apfs_super_refusal +
          b"ls: cannot access '/tmp/hostile-mnt-example': Permission denied\n"), False),
    ('APFS refusal with surviving mount or image write',
     dict(apfs_state, mounted=True, disconnected=True, clean=False,
          output=apfs_disconnect), False),
    ('APFS refusal after kernel BUG',
     dict(apfs_state, output=b'[    0.100000] BUG: invalid page state\n' +
          apfs_super_refusal), False),
])
ext4_super_refusal = (b'[    0.110258] Run /init as init process\n'
                      b'[    0.115269] EXT4-fs (vda): VFS: Found ext4 filesystem with invalid '
                      b'superblock checksum.  Run e2fsck?\n'
                      b"can't mount disk: Not a data message\n"
                      b'[    0.116321] reboot: Restarting system\n')
cases.extend([
    ('measured ext4 invalid superblock checksum ENODATA',
     dict(base_refusal, output=ext4_super_refusal), True),
    ('transient ext4 invalid superblock checksum ENODATA',
     dict(base_refusal, mounted=True, disconnected=True, output=ext4_super_refusal,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint,
          cleanup_output=b'fusermount3: failed to unmount /tmp/hostile-mnt-example: Invalid argument\n',
          cleanup_code=1), True),
    ('ext4 invalid superblock checksum from APFS',
     dict(base_refusal, fs='apfs', output=ext4_super_refusal), False),
    ('ext4 invalid superblock without checksum cause',
     dict(base_refusal, output=b"can't mount disk: Not a data message\n"), False),
    ('ext4 invalid superblock after kernel warning',
     dict(base_refusal, output=b'[    0.100000] WARNING: ext4 unrelated failure\n' +
          ext4_super_refusal), False),
    ('ext4 invalid superblock with unrelated trailing error',
     dict(base_refusal, output=ext4_super_refusal + b'Permission denied\n'), False),
    ('ext4 invalid superblock after successful read',
     dict(base_refusal, mounted=True, disconnected=True, read_ok=True,
          output=ext4_super_refusal, listing_output=enotconn, listing_status=2,
          mountpoint=mountpoint), False),
    ('ext4 invalid superblock with image write or mount left',
     dict(base_refusal, mounted=True, disconnected=True, clean=False,
          output=ext4_super_refusal, listing_output=enotconn, listing_status=2,
          mountpoint=mountpoint), False),
])
ext4_orphan_refusal = (
    b'[    0.104118] Run /init as init process\n'
    b'[    0.108950] EXT4-fs (vda): ext4_check_descriptors: Checksum for group 7 failed (45738!=38359)\n'
    b'[    0.110515] EXT4-fs error (device vda): ext4_ext_check_inode:523: inode #12: comm host1: '
    b'pblk 0 bad header/extent: invalid extent entries - magic f30a, entries 1, max 4(4), depth 0(0)\n'
    b'[    0.110592] EXT4-fs (vda): get orphan inode failed\n'
    b'[    0.110620] EXT4-fs (vda): mount failed\n'
    b"can't mount disk: Structure needs cleaning\n"
    b'[    0.112875] reboot: Restarting system\n')
cases.extend([
    ('measured full-gate ext4 orphan extent EUCLEAN refusal',
     dict(base_refusal, mounted=True, disconnected=True, output=ext4_orphan_refusal,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint,
          cleanup_output=b'fusermount3: failed to unmount /tmp/hostile-mnt-example: Invalid argument\n',
          cleanup_code=1), True),
    ('ext4 orphan extent refusal from wrong filesystem',
     dict(base_refusal, fs='btrfs', output=ext4_orphan_refusal), False),
    ('ext4 orphan extent refusal without orphan failure',
     dict(base_refusal, output=ext4_orphan_refusal.replace(
          b'[    0.110592] EXT4-fs (vda): get orphan inode failed\n', b'')), False),
    ('ext4 orphan extent refusal with different inode extent error',
     dict(base_refusal, output=ext4_orphan_refusal.replace(
          b'invalid extent entries', b'invalid extent header')), False),
    ('ext4 orphan extent refusal with unrelated earlier denial',
     dict(base_refusal, output=b'[    0.101000] Permission denied\n' + ext4_orphan_refusal), False),
    ('ext4 orphan extent refusal with unrelated trailing error',
     dict(base_refusal, output=ext4_orphan_refusal + b'Permission denied\n'), False),
    ('ext4 orphan extent refusal after successful listing',
     dict(base_refusal, mounted=True, disconnected=True, read_ok=True,
          output=ext4_orphan_refusal, listing_output=enotconn,
          listing_status=2, mountpoint=mountpoint), False),
    ('ext4 orphan extent refusal with image write or residual mount',
     dict(base_refusal, mounted=True, disconnected=True, clean=False,
          output=ext4_orphan_refusal, listing_output=enotconn,
          listing_status=2, mountpoint=mountpoint), False),
])
ext4_group_bitmap_refusal = (
    b'[    0.106259] Run /init as init process\n'
    b'[    0.110602] EXT4-fs (vda): ext4_check_descriptors: Block bitmap for group 4 '
    b'not in group (block 8589934855)!\n'
    b'[    0.110636] EXT4-fs (vda): group descriptors corrupted!\n'
    b"can't mount disk: Structure needs cleaning\n"
    b'[    0.111543] reboot: Restarting system\n')
ext4_group14_bitmap_refusal = (
    b'[    0.077100] Run /init as init process\n'
    b'[    0.081131] EXT4-fs (vda): ext4_check_descriptors: Block bitmap for group 14 '
    b'not in group (block 17592186044689)!\n'
    b'[    0.081157] EXT4-fs (vda): group descriptors corrupted!\n'
    b"can't mount disk: Structure needs cleaning\n"
    b'[    0.082002] reboot: Restarting system\n')
ext4_group6_inode_bitmap_refusal = (
    b'[    0.077100] Run /init as init process\n'
    b'[    0.082030] EXT4-fs (vda): ext4_check_descriptors: Inode bitmap for group 6 '
    b'not in group (block 2251799813685529)!\n'
    b'[    0.082050] EXT4-fs (vda): group descriptors corrupted!\n'
    b"can't mount disk: Structure needs cleaning\n"
    b'[    0.082700] reboot: Restarting system\n')
cases.extend([
    ('measured full-gate ext4 group 4 block bitmap EUCLEAN refusal',
     dict(base_refusal, mounted=True, disconnected=True, output=ext4_group_bitmap_refusal,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint,
          cleanup_output=b'fusermount3: failed to unmount /tmp/hostile-mnt-example: Invalid argument\n',
          cleanup_code=1), True),
    ('measured full-gate ext4 group 14 block bitmap EUCLEAN refusal',
     dict(base_refusal, mounted=True, disconnected=True, output=ext4_group14_bitmap_refusal,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint,
          cleanup_output=b'fusermount3: failed to unmount /tmp/hostile-mnt-example: Invalid argument\n',
          cleanup_code=1), True),
    ('measured direct ext4 group 14 block bitmap EUCLEAN refusal',
     dict(base_refusal, output=ext4_group14_bitmap_refusal), True),
    ('measured full-gate ext4 group 6 inode bitmap EUCLEAN refusal with daemon auto-detach',
     dict(base_refusal, mounted=True, disconnected=True,
          output=ext4_group6_inode_bitmap_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), True),
    ('measured direct ext4 group 6 inode bitmap EUCLEAN refusal',
     dict(base_refusal, output=ext4_group6_inode_bitmap_refusal), True),
    ('ext4 group bitmap refusal from wrong filesystem',
     dict(base_refusal, fs='btrfs', output=ext4_group14_bitmap_refusal), False),
    ('ext4 inode table descriptor refusal is not matched as group bitmap',
     dict(base_refusal, output=ext4_group14_bitmap_refusal.replace(
          b'Block bitmap', b'Inode table')), False),
    ('ext4 group bitmap refusal with non-numeric group',
     dict(base_refusal, output=ext4_group6_inode_bitmap_refusal.replace(
          b'group 6', b'group -1')), False),
    ('ext4 group bitmap refusal with non-numeric block',
     dict(base_refusal, output=ext4_group14_bitmap_refusal.replace(
          b'17592186044689', b'-1')), False),
    ('ext4 group bitmap refusal without corrupted descriptor',
     dict(base_refusal, output=ext4_group14_bitmap_refusal.replace(
          b'[    0.081157] EXT4-fs (vda): group descriptors corrupted!\n', b'')), False),
    ('ext4 group bitmap refusal with earlier denial',
     dict(base_refusal, output=b'[    0.075000] Permission denied\n' + ext4_group14_bitmap_refusal), False),
    ('ext4 group bitmap refusal with extra error',
     dict(base_refusal, output=ext4_group14_bitmap_refusal + b'Permission denied\n'), False),
    ('ext4 group bitmap refusal after successful read',
     dict(base_refusal, mounted=True, disconnected=True, read_ok=True,
          output=ext4_group14_bitmap_refusal, listing_output=enotconn,
          listing_status=2, mountpoint=mountpoint), False),
    ('ext4 group bitmap refusal with image write or residual mount',
     dict(base_refusal, mounted=True, disconnected=True, clean=False,
          output=ext4_group14_bitmap_refusal, listing_output=enotconn,
          listing_status=2, mountpoint=mountpoint), False),
])
btrfs_refusal = (b'[    0.106920] Run /init as init process\n'
                 b'[    0.111099] BTRFS: device fsid 885a7196-26ac-4f81-a918-cf6d28129cbf '
                 b'devid 1 transid 8 /dev/0000fe00 (254:0) scanned by host1 (28)\n'
                 b'[    0.111400] BTRFS info (device vda): first mount of filesystem '
                 b'885a7196-26ac-4f81-a918-cf6d28129cbf\n'
                 b'[    0.111780] BTRFS info (device vda): using crc32c (crc32c-lib) checksum algorithm\n'
                 b'[    0.111813] BTRFS error (device vda): superblock checksum mismatch\n'
                 b'[    0.111838] BTRFS error (device vda): open_ctree failed: -22\n'
                 b"can't mount disk: Invalid argument\n"
                 b'[    0.112690] reboot: Restarting system\n')
btrfs_state = dict(code=1, mounted=False, listed=False, timed_out=False,
                   clean=True, fs='btrfs')
empty_mountpoint = (b'total 8\n'
                    b'drwxr-xr-x 2 root root 4096 Dec 30 17:20 .\n'
                    b'drwxrwxrwt 1 root root 4096 Dec 30 17:20 ..\n')
btrfs_auto_detach = dict(btrfs_state, mounted=True, listed=False, read_ok=True,
                         disconnected=False, listing_status=0,
                         listing_output=empty_mountpoint, cleanup_code=None,
                         cleanup_output=b'', output=btrfs_refusal,
                         mountpoint=mountpoint)
cases.extend([
    ('measured Btrfs checksum EINVAL refusal',
     dict(btrfs_state, output=btrfs_refusal), True),
    ('measured Btrfs transient EINVAL and already-detached cleanup',
     dict(btrfs_state, mounted=True, disconnected=True, output=btrfs_refusal,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint,
          cleanup_output=already_unmounted, cleanup_code=0), True),
    ('measured Btrfs E4 run-7 trial-121 auto-detach empty mountpoint listing',
     btrfs_auto_detach, True),
    ('Btrfs auto-detach rejects non-empty mountpoint listing',
     dict(btrfs_auto_detach, listing_output=empty_mountpoint +
          b'drwx------ 2 root root 16384 Dec 30 17:20 lost+found\n'), False),
    ('Btrfs auto-detach rejects mount still present after listing',
     dict(btrfs_auto_detach, listed=True), False),
    ('Btrfs auto-detach rejects run where unmount executed',
     dict(btrfs_auto_detach, cleanup_code=0), False),
    ('Btrfs auto-detach rejects unverified refusal text',
     dict(btrfs_auto_detach, output=b"can't mount disk: Invalid argument\n"), False),
    ('Btrfs daemon auto-detach text after EINVAL with verified disconnect',
     dict(btrfs_state, mounted=True, disconnected=True,
          output=btrfs_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), True),
    ('Btrfs daemon auto-detach text for wrong path',
     dict(btrfs_state, mounted=True, disconnected=True,
          output=btrfs_refusal + b'umount: /tmp/hostile-mnt-other: not mounted.\n',
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), False),
    ('Btrfs daemon auto-detach permission error',
     dict(btrfs_state, mounted=True, disconnected=True,
          output=btrfs_refusal + b'umount: /tmp/hostile-mnt-example: Permission denied\n',
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), False),
    ('Btrfs daemon auto-detach after successful listing',
     dict(btrfs_state, mounted=True, disconnected=True, read_ok=True,
          output=btrfs_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), False),
    ('Btrfs daemon auto-detach while mount or image changed',
     dict(btrfs_state, mounted=True, disconnected=True, clean=False,
          output=btrfs_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), False),
    ('Btrfs EINVAL with unrelated trailing permission denial',
     dict(btrfs_state, output=btrfs_refusal + b'Permission denied\n'), False),
    ('Btrfs EINVAL with unrelated preceding failure',
     dict(btrfs_state, output=b'[    0.100000] unrelated failure\n' + btrfs_refusal), False),
    ('Btrfs checksum EINVAL from another filesystem',
     dict(btrfs_state, fs='ext4', output=btrfs_refusal), False),
])
xfs_sb_crc_refusal = (
    b'[    0.064060] Run /init as init process\n'
    b'[    0.070836] XFS (vda): Metadata CRC error detected at xfs_sb_read_verify+0x125/0x140, xfs_sb block 0x0 \n'
    b'[    0.070944] XFS (vda): Unmount and run xfs_repair\n'
    b'[    0.070952] XFS (vda): First 128 bytes of corrupted metadata buffer:\n'
    b'[    0.070958] 00000000: 58 46 53 42 00 00 10 00 00 00 00 00 00 01 40 00  XFSB..........@.\n'
    b'[    0.070965] 00000010: 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00  ................\n'
    b'[    0.070971] 00000020: 5c 7e 32 65 8c 06 46 b1 93 dc 74 bc 75 1e db 12  \\~2e..F...t.u...\n'
    b'[    0.070976] 00000030: 00 00 00 00 00 01 00 07 00 00 00 00 00 00 00 80  ................\n'
    b'[    0.070981] 00000040: 00 00 00 00 00 00 00 81 00 00 00 00 00 00 00 82  ................\n'
    b'[    0.070992] 00000050: 00 00 00 01 00 00 50 00 00 00 00 04 00 00 00 00  ......P.........\n'
    b'[    0.070998] 00000060: 00 00 40 00 b4 a5 02 00 02 00 00 08 00 00 00 00  ..@.............\n'
    b'[    0.071003] 00000070: 00 00 00 00 00 00 00 00 0c 09 09 03 0f 00 00 19  ................\n'
    b'[    0.071009] XFS (vda): SB validate failed with error -74.\n'
    b"can't mount disk: Structure needs cleaning\n"
    b'[    0.074380] reboot: Restarting system\n')
xfs_state = dict(code=1, mounted=False, listed=False, timed_out=False,
                 clean=True, fs='xfs')
xfs_auto_detach = dict(xfs_state, mounted=True, listed=False, read_ok=True,
                       disconnected=False, listing_status=0,
                       listing_output=empty_mountpoint, cleanup_code=None,
                       cleanup_output=b'', output=xfs_sb_crc_refusal,
                       mountpoint=mountpoint)
cases.extend([
    ('measured XFS superblock CRC EUCLEAN refusal',
     dict(xfs_state, output=xfs_sb_crc_refusal), True),
    ('measured XFS superblock CRC refusal with verified disconnect and cleanup race',
     dict(xfs_state, mounted=True, disconnected=True, output=xfs_sb_crc_refusal,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint,
          cleanup_output=b'fusermount3: failed to unmount /tmp/hostile-mnt-example: Invalid argument\n',
          cleanup_code=1), True),
    ('measured XFS superblock CRC refusal with daemon auto-detach text',
     dict(xfs_state, mounted=True, disconnected=True,
          output=xfs_sb_crc_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), True),
    ('measured XFS superblock CRC refusal with auto-detach empty mountpoint listing',
     xfs_auto_detach, True),
    ('XFS superblock CRC refusal from wrong filesystem',
     dict(xfs_state, fs='ext4', output=xfs_sb_crc_refusal), False),
    ('XFS superblock CRC refusal with wrong error code',
     dict(xfs_state, output=xfs_sb_crc_refusal.replace(
          b'SB validate failed with error -74.',
          b'SB validate failed with error -22.')), False),
    ('XFS superblock CRC refusal missing Unmount and run xfs_repair',
     dict(xfs_state, output=xfs_sb_crc_refusal.replace(
          b'[    0.070944] XFS (vda): Unmount and run xfs_repair\n', b'')), False),
    ('XFS superblock CRC refusal with truncated 7-line hex dump',
     dict(xfs_state, output=xfs_sb_crc_refusal.replace(
          b'[    0.071003] 00000070: 00 00 00 00 00 00 00 00 0c 09 09 03 0f 00 00 19  ................\n',
          b'')), False),
    ('XFS superblock CRC refusal with earlier diagnostic',
     dict(xfs_state, output=b'[    0.060000] Permission denied\n' + xfs_sb_crc_refusal), False),
    ('XFS superblock CRC refusal with trailing diagnostic',
     dict(xfs_state, output=xfs_sb_crc_refusal + b'Permission denied\n'), False),
    ('XFS superblock CRC refusal after successful read with mount still listed',
     dict(xfs_auto_detach, read_ok=True, listed=True), False),
    ('XFS superblock CRC refusal with read_ok on disconnect',
     dict(xfs_state, mounted=True, disconnected=True, read_ok=True,
          output=xfs_sb_crc_refusal, listing_output=enotconn,
          listing_status=2, mountpoint=mountpoint), False),
    ('XFS superblock CRC refusal with image write or residual mount',
     dict(xfs_state, mounted=True, disconnected=True, clean=False,
          output=xfs_sb_crc_refusal, listing_output=enotconn,
          listing_status=2, mountpoint=mountpoint), False),
])
xfs_inobt_crc_refusal = (
    b'[    0.075353] Run /init as init process\n'
    b'[    0.082483] XFS (vda): Mounting V5 Filesystem 32e86365-7dbf-4fef-81fc-a1b91f8e590e\n'
    b'[    0.084515] XFS (vda): Metadata CRC error detected at xfs_inobt_read_verify+0x15/0x80, xfs_inobt block 0x18 \n'
    b'[    0.084583] XFS (vda): Unmount and run xfs_repair\n'
    b'[    0.084598] XFS (vda): First 128 bytes of corrupted metadata buffer:\n'
    b'[    0.084611] 00000000: 49 41 42 33 00 00 00 01 ff ff ff ff ff ff ff ff  IAB3............\n'
    b'[    0.084623] 00000010: 00 00 00 00 00 00 00 18 00 00 00 00 00 00 00 00  ................\n'
    b'[    0.084635] 00000020: 32 e8 63 65 7d bf 4f ef 81 fc a1 b9 1f 8e 59 0e  2.ce}.O.......Y.\n'
    b'[    0.084646] 00000030: 00 00 00 00 c9 29 85 be 00 00 00 80 00 00 40 3d  .....)........@=\n'
    b'[    0.084665] 00000040: ff ff ff ff ff ff ff f8 00 00 00 00 00 00 00 00  ................\n'
    b'[    0.084676] 00000050: 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00  ................\n'
    b'[    0.084687] 00000060: 00 00 40 00 b4 a5 02 00 02 00 00 08 00 00 00 00  ..@.............\n'
    b'[    0.084697] 00000070: 00 00 00 00 00 00 00 00 0c 09 09 03 0f 00 00 19  ................\n'
    b'[    0.084708] XFS (vda): metadata I/O error in "xfs_btree_read_buf_block+0x93/0x110" at daddr 0x18 len 8 error 74\n'
    b'[    0.084729] XFS (vda): Failed to read root inode 0x80, error 117\n'
    b'[    0.084751] XFS (vda): Uncorrected metadata errors detected; please run xfs_repair.\n'
    b"can't mount disk: Structure needs cleaning\n"
    b'[    0.090012] reboot: Restarting system\n')
xfs_inobt_auto_detach = dict(xfs_auto_detach, output=xfs_inobt_crc_refusal)
cases.extend([
    ('measured XFS inobt CRC EUCLEAN refusal',
     dict(xfs_state, output=xfs_inobt_crc_refusal), True),
    ('measured XFS inobt CRC refusal with verified disconnect and daemon auto-detach text',
     dict(xfs_state, mounted=True, disconnected=True,
          output=xfs_inobt_crc_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), True),
    ('measured XFS inobt CRC refusal with auto-detach empty mountpoint listing',
     xfs_inobt_auto_detach, True),
    ('XFS inobt CRC refusal from wrong filesystem',
     dict(xfs_state, fs='ext4', output=xfs_inobt_crc_refusal), False),
    ('XFS inobt CRC refusal with wrong verifier',
     dict(xfs_state, output=xfs_inobt_crc_refusal.replace(
          b'xfs_inobt_read_verify', b'xfs_agf_read_verify')), False),
    ('XFS inobt CRC refusal with wrong metadata I/O error code',
     dict(xfs_state, output=xfs_inobt_crc_refusal.replace(
          b'len 8 error 74', b'len 8 error 22')), False),
    ('XFS inobt CRC refusal with wrong root inode error code',
     dict(xfs_state, output=xfs_inobt_crc_refusal.replace(
          b'Failed to read root inode 0x80, error 117',
          b'Failed to read root inode 0x80, error 5')), False),
    ('XFS inobt CRC refusal with wrong hex dump offset',
     dict(xfs_state, output=xfs_inobt_crc_refusal.replace(
          b'00000070:', b'00000080:')), False),
    ('XFS inobt CRC refusal with earlier diagnostic',
     dict(xfs_state, output=b'[    0.070000] Permission denied\n' + xfs_inobt_crc_refusal), False),
    ('XFS inobt CRC refusal with trailing diagnostic',
     dict(xfs_state, output=xfs_inobt_crc_refusal + b'Permission denied\n'), False),
    ('XFS inobt CRC refusal with mount still listed',
     dict(xfs_inobt_auto_detach, listed=True), False),
    ('XFS inobt CRC refusal with image write or residual mount',
     dict(xfs_state, mounted=True, disconnected=True, clean=False,
          output=xfs_inobt_crc_refusal, listing_output=enotconn,
          listing_status=2, mountpoint=mountpoint), False),
])
xfs_agi_crc_refusal = (
    b'[    0.063190] Run /init as init process\n'
    b'[    0.069497] XFS (vda): Mounting V5 Filesystem feb60be4-b0b6-49d5-aeae-452b5eae0b6c\n'
    b'[    0.071016] XFS (vda): Metadata CRC error detected at xfs_agi_read_verify+0x69/0xc0, xfs_agi block 0x2 \n'
    b'[    0.071063] XFS (vda): Unmount and run xfs_repair\n'
    b'[    0.071070] XFS (vda): First 128 bytes of corrupted metadata buffer:\n'
    b'[    0.071076] 00000000: 58 41 47 49 04 00 00 01 00 00 00 00 00 00 50 00  XAGI..........P.\n'
    b'[    0.071082] 00000010: 00 00 00 40 00 00 00 03 00 00 00 01 00 00 00 3d  ...@...........=\n'
    b'[    0.071087] 00000020: 00 00 00 80 ff ff ff ff ff ff ff ff ff ff ff ff  ................\n'
    b'[    0.071093] 00000030: ff ff ff ff ff ff ff ff ff ff ff ff ff ff ff ff  ................\n'
    b'[    0.071103] 00000040: ff ff ff ff ff ff ff ff ff ff ff ff ff ff ff ff  ................\n'
    b'[    0.071108] 00000050: ff ff ff ff ff ff ff ff ff ff ff ff ff ff ff ff  ................\n'
    b'[    0.071113] 00000060: ff ff ff ff ff ff ff ff ff ff ff ff ff ff ff ff  ................\n'
    b'[    0.071118] 00000070: ff ff ff ff ff ff ff ff ff ff ff ff ff ff ff ff  ................\n'
    b'[    0.071124] XFS (vda): metadata I/O error in "xfs_read_agi+0x95/0x120" at daddr 0x2 len 1 error 74\n'
    b'[    0.071132] XFS (vda): xfs_imap_lookup: xfs_ialloc_read_agi() returned error -117, agno 0\n'
    b'[    0.071139] XFS (vda): Failed to read root inode 0x80, error 117\n'
    b'[    0.071150] XFS (vda): Uncorrected metadata errors detected; please run xfs_repair.\n'
    b"can't mount disk: Structure needs cleaning\n"
    b'[    0.075020] reboot: Restarting system\n')
xfs_agi_auto_detach = dict(xfs_auto_detach, output=xfs_agi_crc_refusal)
cases.extend([
    ('measured XFS AGI CRC EUCLEAN refusal',
     dict(xfs_state, output=xfs_agi_crc_refusal), True),
    ('measured XFS AGI CRC refusal with verified disconnect and daemon auto-detach text',
     dict(xfs_state, mounted=True, disconnected=True,
          output=xfs_agi_crc_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), True),
    ('measured XFS AGI CRC refusal with auto-detach empty mountpoint listing',
     xfs_agi_auto_detach, True),
    ('XFS AGI CRC refusal from wrong filesystem',
     dict(xfs_state, fs='ext4', output=xfs_agi_crc_refusal), False),
    ('XFS AGI CRC refusal with wrong verifier',
     dict(xfs_state, output=xfs_agi_crc_refusal.replace(
          b'xfs_agi_read_verify', b'xfs_agf_read_verify')), False),
    ('XFS AGI CRC refusal with wrong metadata I/O error code',
     dict(xfs_state, output=xfs_agi_crc_refusal.replace(
          b'len 1 error 74', b'len 1 error 22')), False),
    ('XFS AGI CRC refusal with wrong imap lookup error code',
     dict(xfs_state, output=xfs_agi_crc_refusal.replace(
          b'returned error -117, agno 0', b'returned error -22, agno 0')), False),
    ('XFS AGI CRC refusal with wrong root inode error code',
     dict(xfs_state, output=xfs_agi_crc_refusal.replace(
          b'Failed to read root inode 0x80, error 117',
          b'Failed to read root inode 0x80, error 5')), False),
    ('XFS AGI CRC refusal with wrong hex dump offset',
     dict(xfs_state, output=xfs_agi_crc_refusal.replace(
          b'00000070:', b'00000080:')), False),
    ('XFS AGI CRC refusal with earlier diagnostic',
     dict(xfs_state, output=b'[    0.060000] Permission denied\n' + xfs_agi_crc_refusal), False),
    ('XFS AGI CRC refusal with trailing diagnostic',
     dict(xfs_state, output=xfs_agi_crc_refusal + b'Permission denied\n'), False),
    ('XFS AGI CRC refusal with mount still listed',
     dict(xfs_agi_auto_detach, listed=True), False),
    ('XFS AGI CRC refusal with image write or residual mount',
     dict(xfs_state, mounted=True, disconnected=True, clean=False,
          output=xfs_agi_crc_refusal, listing_output=enotconn,
          listing_status=2, mountpoint=mountpoint), False),
])
xfs_dinode_corruption_refusal = (
    b'[    0.065974] Run /init as init process\n'
    b'[    0.072868] XFS (vda): Mounting V5 Filesystem b7ca1f03-af3c-46ce-afa9-a73d3324f94d\n'
    b'[    0.074621] XFS (vda): Metadata corruption detected at xfs_dinode_verify+0x1b0/0x7b0, inode 0x80 dinode\n'
    b'[    0.074686] XFS (vda): Unmount and run xfs_repair\n'
    b'[    0.074693] XFS (vda): First 128 bytes of corrupted metadata buffer:\n'
    b'[    0.074700] 00000000: 49 4e 41 ed 03 01 00 00 00 00 00 00 00 00 00 00  INA.............\n'
    b'[    0.074706] 00000010: 00 00 00 02 00 00 00 00 00 00 00 00 00 00 00 00  ................\n'
    b'[    0.074711] 00000020: 36 c3 97 3b 4e f8 6b 60 36 c3 97 33 4e f8 6b 60  6..;N.k`6..3N.k`\n'
    b'[    0.074717] 00000030: 36 c3 97 33 4e f8 6b 60 00 00 00 00 00 00 00 06  6..3N.k`........\n'
    b'[    0.074728] 00000040: 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00  ................\n'
    b'[    0.074734] 00000050: 00 00 00 02 00 00 00 00 00 00 00 00 00 00 00 00  ................\n'
    b'[    0.074739] 00000060: ff ff ff ff 63 d8 12 ee 00 00 00 00 00 00 00 02  ....c...........\n'
    b'[    0.074744] 00000070: 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 18  ................\n'
    b'[    0.074751] XFS (vda): Failed to read root inode 0x80, error 117\n'
    b"can't mount disk: Structure needs cleaning\n"
    b'[    0.078624] reboot: Restarting system\n')
xfs_dinode_auto_detach = dict(xfs_auto_detach, output=xfs_dinode_corruption_refusal)
cases.extend([
    ('measured XFS dinode corruption EUCLEAN refusal',
     dict(xfs_state, output=xfs_dinode_corruption_refusal), True),
    ('measured XFS dinode corruption refusal with verified disconnect and daemon auto-detach text',
     dict(xfs_state, mounted=True, disconnected=True,
          output=xfs_dinode_corruption_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), True),
    ('measured XFS dinode corruption refusal with auto-detach empty mountpoint listing',
     xfs_dinode_auto_detach, True),
    ('XFS dinode corruption refusal from wrong filesystem',
     dict(xfs_state, fs='ext4', output=xfs_dinode_corruption_refusal), False),
    ('XFS dinode corruption refusal with wrong verifier',
     dict(xfs_state, output=xfs_dinode_corruption_refusal.replace(
          b'xfs_dinode_verify', b'xfs_agf_read_verify')), False),
    ('XFS dinode corruption refusal with wrong root inode error code',
     dict(xfs_state, output=xfs_dinode_corruption_refusal.replace(
          b'Failed to read root inode 0x80, error 117',
          b'Failed to read root inode 0x80, error 5')), False),
    ('XFS dinode corruption refusal with wrong hex dump offset',
     dict(xfs_state, output=xfs_dinode_corruption_refusal.replace(
          b'00000070:', b'00000080:')), False),
    ('XFS dinode corruption refusal with earlier diagnostic',
     dict(xfs_state, output=b'[    0.060000] Permission denied\n' + xfs_dinode_corruption_refusal), False),
    ('XFS dinode corruption refusal with trailing diagnostic',
     dict(xfs_state, output=xfs_dinode_corruption_refusal + b'Permission denied\n'), False),
    ('XFS dinode corruption refusal with mount still listed',
     dict(xfs_dinode_auto_detach, listed=True), False),
    ('XFS dinode corruption refusal with image write or residual mount',
     dict(xfs_state, mounted=True, disconnected=True, clean=False,
          output=xfs_dinode_corruption_refusal, listing_output=enotconn,
          listing_status=2, mountpoint=mountpoint), False),
])
ntfs_logfile_refusal = (
    b'[    0.067309] Run /init as init process\n'
    b'[    0.072050] ntfs3(vda): ino=2, mi_enum_attr\n'
    b'[    0.072072] ntfs3(vda): Failed to load $LogFile (-2).\n'
    b"can't mount disk: No such file or directory\n"
    b'[    0.072872] reboot: Restarting system\n')
ntfs_state = dict(code=1, mounted=False, listed=False, timed_out=False,
                  clean=True, fs='ntfs3')
ntfs_auto_detach = dict(ntfs_state, mounted=True, listed=False, read_ok=True,
                        disconnected=False, listing_status=0,
                        listing_output=empty_mountpoint, cleanup_code=None,
                        cleanup_output=b'', output=ntfs_logfile_refusal,
                        mountpoint=mountpoint)
cases.extend([
    ('measured NTFS3 $LogFile ENOENT refusal',
     dict(ntfs_state, output=ntfs_logfile_refusal), True),
    ('measured NTFS3 $LogFile refusal with verified disconnect and daemon auto-detach text',
     dict(ntfs_state, mounted=True, disconnected=True,
          output=ntfs_logfile_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), True),
    ('measured NTFS3 $LogFile refusal with auto-detach empty mountpoint listing',
     ntfs_auto_detach, True),
    ('NTFS3 $LogFile refusal from wrong filesystem',
     dict(ntfs_state, fs='ext4', output=ntfs_logfile_refusal), False),
    ('NTFS3 $LogFile refusal from unmapped ntfs name',
     dict(ntfs_state, fs='ntfs', output=ntfs_logfile_refusal), False),
    ('NTFS3 $LogFile refusal with wrong inode',
     dict(ntfs_state, output=ntfs_logfile_refusal.replace(
          b'ino=2', b'ino=3')), False),
    ('NTFS3 $LogFile refusal with wrong error code',
     dict(ntfs_state, output=ntfs_logfile_refusal.replace(
          b'(-2)', b'(-22)')), False),
    ('NTFS3 $LogFile refusal missing mi_enum_attr',
     dict(ntfs_state, output=ntfs_logfile_refusal.replace(
          b'[    0.072050] ntfs3(vda): ino=2, mi_enum_attr\n', b'')), False),
    ('NTFS3 $LogFile refusal with earlier diagnostic',
     dict(ntfs_state, output=b'[    0.060000] Permission denied\n' + ntfs_logfile_refusal), False),
    ('NTFS3 $LogFile refusal with trailing diagnostic',
     dict(ntfs_state, output=ntfs_logfile_refusal + b'Permission denied\n'), False),
    ('NTFS3 $LogFile refusal with mount still listed',
     dict(ntfs_auto_detach, listed=True), False),
    ('NTFS3 $LogFile refusal with image write or residual mount',
     dict(ntfs_state, mounted=True, disconnected=True, clean=False,
          output=ntfs_logfile_refusal, listing_output=enotconn,
          listing_status=2, mountpoint=mountpoint), False),
])
ntfs_badclus_refusal = (
    b'[    0.063604] Run /init as init process\n'
    b'[    0.070373] ntfs3(vda): ino=8, mi_enum_attr\n'
    b'[    0.070401] ntfs3(vda): Failed to load $BadClus (-22).\n'
    b"can't mount disk: Invalid argument\n"
    b'[    0.071129] reboot: Restarting system\n')
ntfs_badclus_auto_detach = dict(ntfs_auto_detach, output=ntfs_badclus_refusal)
cases.extend([
    ('measured NTFS3 $BadClus EINVAL refusal',
     dict(ntfs_state, output=ntfs_badclus_refusal), True),
    ('measured NTFS3 $BadClus refusal with verified disconnect and daemon auto-detach text',
     dict(ntfs_state, mounted=True, disconnected=True,
          output=ntfs_badclus_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), True),
    ('measured NTFS3 $BadClus refusal with auto-detach empty mountpoint listing',
     ntfs_badclus_auto_detach, True),
    ('NTFS3 $BadClus refusal from wrong filesystem',
     dict(ntfs_state, fs='ext4', output=ntfs_badclus_refusal), False),
    ('NTFS3 $BadClus refusal from unmapped ntfs name',
     dict(ntfs_state, fs='ntfs', output=ntfs_badclus_refusal), False),
    ('NTFS3 refusal cross-paired ino=8 with $LogFile',
     dict(ntfs_state, output=ntfs_logfile_refusal.replace(
          b'ino=2', b'ino=8')), False),
    ('NTFS3 $BadClus refusal cross-paired with No such file or directory',
     dict(ntfs_state, output=ntfs_badclus_refusal.replace(
          b"can't mount disk: Invalid argument",
          b"can't mount disk: No such file or directory")), False),
    ('NTFS3 $BadClus refusal with wrong error code',
     dict(ntfs_state, output=ntfs_badclus_refusal.replace(
          b'(-22)', b'(-2)')), False),
    ('NTFS3 $BadClus refusal with wrong inode',
     dict(ntfs_state, output=ntfs_badclus_refusal.replace(
          b'ino=8', b'ino=9')), False),
    ('NTFS3 $BadClus refusal with wrong mi_enum_attr text',
     dict(ntfs_state, output=ntfs_badclus_refusal.replace(
          b'mi_enum_attr', b'mi_read')), False),
    ('NTFS3 $BadClus refusal with earlier diagnostic',
     dict(ntfs_state, output=b'[    0.060000] Permission denied\n' + ntfs_badclus_refusal), False),
    ('NTFS3 $BadClus refusal with trailing diagnostic',
     dict(ntfs_state, output=ntfs_badclus_refusal + b'Permission denied\n'), False),
    ('NTFS3 $BadClus refusal with mount still listed',
     dict(ntfs_badclus_auto_detach, listed=True), False),
    ('NTFS3 $BadClus refusal with image write or residual mount',
     dict(ntfs_state, mounted=True, disconnected=True, clean=False,
          output=ntfs_badclus_refusal, listing_output=enotconn,
          listing_status=2, mountpoint=mountpoint), False),
])
ntfs_bitmap_refusal = (
    b'[    0.065591] Run /init as init process\n'
    b'[    0.070554] ntfs3(vda): Failed to load $Bitmap (-2).\n'
    b"can't mount disk: No such file or directory\n"
    b'[    0.071804] reboot: Restarting system\n')
ntfs_bitmap_auto_detach = dict(ntfs_auto_detach, output=ntfs_bitmap_refusal)
cases.extend([
    ('measured NTFS3 $Bitmap ENOENT refusal',
     dict(ntfs_state, output=ntfs_bitmap_refusal), True),
    ('measured NTFS3 $Bitmap refusal with verified disconnect and daemon auto-detach text',
     dict(ntfs_state, mounted=True, disconnected=True,
          output=ntfs_bitmap_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), True),
    ('measured NTFS3 $Bitmap refusal with auto-detach empty mountpoint listing',
     ntfs_bitmap_auto_detach, True),
    ('NTFS3 $Bitmap refusal from wrong filesystem',
     dict(ntfs_state, fs='ext4', output=ntfs_bitmap_refusal), False),
    ('NTFS3 $Bitmap refusal from unmapped ntfs name',
     dict(ntfs_state, fs='ntfs', output=ntfs_bitmap_refusal), False),
    ('NTFS3 $Bitmap refusal with wrong error code',
     dict(ntfs_state, output=ntfs_bitmap_refusal.replace(
          b'(-2)', b'(-22)')), False),
    ('NTFS3 $Bitmap refusal cross-paired with Invalid argument',
     dict(ntfs_state, output=ntfs_bitmap_refusal.replace(
          b"can't mount disk: No such file or directory",
          b"can't mount disk: Invalid argument")), False),
    ('NTFS3 $Bitmap refusal for unmeasured metadata file $MFT',
     dict(ntfs_state, output=ntfs_bitmap_refusal.replace(
          b'$Bitmap', b'$MFT')), False),
    ('NTFS3 $Bitmap refusal with earlier diagnostic',
     dict(ntfs_state, output=b'[    0.060000] Permission denied\n' + ntfs_bitmap_refusal), False),
    ('NTFS3 $Bitmap refusal with trailing diagnostic',
     dict(ntfs_state, output=ntfs_bitmap_refusal + b'Permission denied\n'), False),
    ('NTFS3 $Bitmap refusal with mount still listed',
     dict(ntfs_bitmap_auto_detach, listed=True), False),
    ('NTFS3 $Bitmap refusal with image write or residual mount',
     dict(ntfs_state, mounted=True, disconnected=True, clean=False,
          output=ntfs_bitmap_refusal, listing_output=enotconn,
          listing_status=2, mountpoint=mountpoint), False),
])
ntfs_direct_badclus_refusal = (
    b'[    0.065591] Run /init as init process\n'
    b'[    0.072286] ntfs3(vda): Failed to load $BadClus (-22).\n'
    b"can't mount disk: Invalid argument\n"
    b'[    0.073076] reboot: Restarting system\n')
ntfs_direct_badclus_auto_detach = dict(ntfs_auto_detach, output=ntfs_direct_badclus_refusal)
cases.extend([
    ('measured NTFS3 direct $BadClus EINVAL refusal',
     dict(ntfs_state, output=ntfs_direct_badclus_refusal), True),
    ('measured NTFS3 direct $BadClus refusal with verified disconnect and daemon auto-detach text',
     dict(ntfs_state, mounted=True, disconnected=True,
          output=ntfs_direct_badclus_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), True),
    ('measured NTFS3 direct $BadClus refusal with auto-detach empty mountpoint listing',
     ntfs_direct_badclus_auto_detach, True),
    ('NTFS3 direct $BadClus refusal from wrong filesystem',
     dict(ntfs_state, fs='ext4', output=ntfs_direct_badclus_refusal), False),
    ('NTFS3 direct $BadClus refusal from unmapped ntfs name',
     dict(ntfs_state, fs='ntfs', output=ntfs_direct_badclus_refusal), False),
    ('NTFS3 direct $BadClus refusal with wrong error code',
     dict(ntfs_state, output=ntfs_direct_badclus_refusal.replace(
          b'(-22)', b'(-2)')), False),
    ('NTFS3 direct $BadClus refusal cross-paired with No such file or directory',
     dict(ntfs_state, output=ntfs_direct_badclus_refusal.replace(
          b"can't mount disk: Invalid argument",
          b"can't mount disk: No such file or directory")), False),
    ('NTFS3 direct $BadClus refusal for unmeasured metadata file $MFT',
     dict(ntfs_state, output=ntfs_direct_badclus_refusal.replace(
          b'$BadClus', b'$MFT')), False),
    ('NTFS3 direct $BadClus refusal with earlier diagnostic',
     dict(ntfs_state, output=b'[    0.060000] Permission denied\n' + ntfs_direct_badclus_refusal), False),
    ('NTFS3 direct $BadClus refusal with trailing diagnostic',
     dict(ntfs_state, output=ntfs_direct_badclus_refusal + b'Permission denied\n'), False),
    ('NTFS3 direct $BadClus refusal with mount still listed',
     dict(ntfs_direct_badclus_auto_detach, listed=True), False),
    ('NTFS3 direct $BadClus refusal with image write or residual mount',
     dict(ntfs_state, mounted=True, disconnected=True, clean=False,
          output=ntfs_direct_badclus_refusal, listing_output=enotconn,
          listing_status=2, mountpoint=mountpoint), False),
])
ntfs_secure_refusal = (
    b'[    0.076405] Run /init as init process\n'
    b'[    0.082273] ntfs3(vda): ino=9, mi_enum_attr\n'
    b'[    0.082305] ntfs3(vda): Failed to load $Secure (-22).\n'
    b'[    0.082328] ntfs3(vda): Failed to initialize $Secure (-22).\n'
    b"can't mount disk: Invalid argument\n"
    b'[    0.083073] reboot: Restarting system\n')
ntfs_secure_auto_detach = dict(ntfs_auto_detach, output=ntfs_secure_refusal)
cases.extend([
    ('measured NTFS3 $Secure EINVAL refusal',
     dict(ntfs_state, output=ntfs_secure_refusal), True),
    ('measured NTFS3 $Secure refusal with verified disconnect and cleanup race',
     dict(ntfs_state, mounted=True, disconnected=True, output=ntfs_secure_refusal,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint,
          cleanup_output=b'fusermount3: failed to unmount /tmp/hostile-mnt-example: Invalid argument\n',
          cleanup_code=1), True),
    ('measured NTFS3 $Secure refusal with verified disconnect and daemon auto-detach text',
     dict(ntfs_state, mounted=True, disconnected=True,
          output=ntfs_secure_refusal + already_unmounted,
          listing_output=enotconn, listing_status=2, mountpoint=mountpoint), True),
    ('measured NTFS3 $Secure refusal with auto-detach empty mountpoint listing',
     ntfs_secure_auto_detach, True),
    ('NTFS3 $Secure refusal from wrong filesystem',
     dict(ntfs_state, fs='ext4', output=ntfs_secure_refusal), False),
    ('NTFS3 $Secure refusal from unmapped ntfs name',
     dict(ntfs_state, fs='ntfs', output=ntfs_secure_refusal), False),
    ('NTFS3 $Secure refusal with wrong inode',
     dict(ntfs_state, output=ntfs_secure_refusal.replace(
          b'ino=9', b'ino=8')), False),
    ('NTFS3 $Secure refusal with wrong error code',
     dict(ntfs_state, output=ntfs_secure_refusal.replace(
          b'(-22)', b'(-2)')), False),
    ('NTFS3 $Secure refusal missing Failed to initialize $Secure (-22).',
     dict(ntfs_state, output=ntfs_secure_refusal.replace(
          b'[    0.082328] ntfs3(vda): Failed to initialize $Secure (-22).\n', b'')), False),
    ('NTFS3 $Secure refusal cross-paired with No such file or directory',
     dict(ntfs_state, output=ntfs_secure_refusal.replace(
          b"can't mount disk: Invalid argument",
          b"can't mount disk: No such file or directory")), False),
    ('NTFS3 $Secure refusal with earlier diagnostic',
     dict(ntfs_state, output=b'[    0.070000] Permission denied\n' + ntfs_secure_refusal), False),
    ('NTFS3 $Secure refusal with trailing diagnostic',
     dict(ntfs_state, output=ntfs_secure_refusal + b'Permission denied\n'), False),
    ('NTFS3 $Secure refusal with mount still listed',
     dict(ntfs_secure_auto_detach, listed=True), False),
    ('NTFS3 $Secure refusal with image write or residual mount',
     dict(ntfs_state, mounted=True, disconnected=True, clean=False,
          output=ntfs_secure_refusal, listing_output=enotconn,
          listing_status=2, mountpoint=mountpoint), False),
])
bad = 0
for n, (label, state, expected) in enumerate(cases, 1):
    got = mount.classify(**state) is None
    good = got == expected
    print('%s %d - %s' % ('ok' if good else 'not ok', n, label))
    bad += not good
path = pathlib.Path('/tmp/hostile-listing-fixture')
listing_cases = [
    ('empty successful listing has no root evidence', 0, b'', False),
    ('header-only successful listing has no root entries', 0, b'total 0\n', False),
    ('successful listing has root dot entries', 0,
     b'total 4\ndrwxr-xr-x 1 root root 0 Dec 29 10:19 .\n'
     b'drwxrwxrwt 1 root root 4096 Dec 29 10:22 ..\n', True),
    ('named listing error', 2, b"ls: cannot access '/tmp/hostile-listing-fixture': Input/output error\n", True),
    ('signaled ls after named error', -11, b"ls: cannot access '/tmp/hostile-listing-fixture': Input/output error\n", False),
    ('unrelated ls error', 2, b"ls: invalid option -- 'z'\n", False),
]
for n, (label, status, output, expected) in enumerate(listing_cases, len(cases) + 1):
    good = mount.listing_named(status, output, path) == expected
    print('%s %d - %s' % ('ok' if good else 'not ok', n, label))
    bad += not good
with tempfile.TemporaryDirectory(prefix='hostile-mount-unit.') as temp:
    scratch = pathlib.Path(temp)
    image = scratch / 'ntfs-11.img'
    trace = scratch / 'ntfs.base.trace'
    binary = scratch / 'lklfuse-original'
    probe = scratch / 'probe-original'
    logfile = scratch / 'ntfs-11.mount.log'
    for path in (image, trace, binary, probe, logfile):
        path.write_bytes(path.name.encode())
    external = scratch / 'external'
    prior = os.environ.get('HOSTILE_KEEP')
    os.environ['HOSTILE_KEEP'] = str(external)
    try:
        mount.preserve('ntfs-11', image, trace, binary, probe, logfile, scratch, 11)
    finally:
        if prior is None:
            del os.environ['HOSTILE_KEEP']
        else:
            os.environ['HOSTILE_KEEP'] = prior
    kept = external / 'ntfs-11'
    good = all((kept / name).is_file() for name in
               ('ntfs-11.img', 'ntfs.base.trace', 'lklfuse', 'probe',
                'ntfs-11.mount.log', 'offset.txt', 'replay.sh'))
    good = good and b'type=ntfs3,ro' in (kept / 'replay.sh').read_bytes()
    print('%s %d - red mount keeps a replayable image, trace, binaries and log' %
          ('ok' if good else 'not ok', len(cases) + len(listing_cases) + 1))
    bad += not good
    actual_run, actual_mounted = mount.run_mount, mount.mounted
    def broken(*args, **kwargs):
        mount.mountpoint_for(scratch, 'failure').mkdir()
        raise OSError('fixture mount failure')
    mount.run_mount = broken
    mount.mounted = lambda path: False
    try:
        reason, error_log = mount.safe_mount(binary, image, 'ntfs3', scratch, 'failure')
    finally:
        mount.run_mount, mount.mounted = actual_run, actual_mounted
    good = (bool(reason) and b'fixture mount failure' in error_log.read_bytes() and
            not mount.mountpoint_for(scratch, 'failure').exists())
    print('%s %d - unexpected mount error becomes a retained red log' %
          ('ok' if good else 'not ok', len(cases) + len(listing_cases) + 2))
    bad += not good
scratch_path = pathlib.Path('/work/tmp/hostile-mount.fixture')
good = mount.mountpoint_for(scratch_path, 'ntfs-baseline').parent == pathlib.Path('/tmp')
print('%s %d - mountpoint uses the same directory as passing gate0b mounts' %
      ('ok' if good else 'not ok', len(cases) + len(listing_cases) + 3))
bad += not good
good = tuple(fs for fs, _ in mount.FILESYSTEMS) == (
    'ext4', 'btrfs', 'xfs', 'ntfs', 'f2fs', 'exfat', 'vfat', 'apfs')
print('%s %d - every root parser has a mounted mutation row' %
      ('ok' if good else 'not ok', len(cases) + len(listing_cases) + 4))
bad += not good
good = (mount.select_offsets('ext4', [0, 34816, 69631]) == [0, 34816, 69631] and
        mount.select_offsets('ntfs', [0, 1, 2, 3, 70000, 70001]) == [0, 1, 70000, 70001])
print('%s %d - traced byte selection covers short and late-reading parsers' %
      ('ok' if good else 'not ok', len(cases) + len(listing_cases) + 5))
bad += not good
place = pathlib.Path('/tmp/hostile-mnt-example')
good = (mount.disconnected_listing(2, b"ls: cannot access '/tmp/hostile-mnt-example': "
           b'Transport endpoint is not connected\n', place) and
        not mount.disconnected_listing(2, b"ls: cannot access '/tmp/hostile-mnt-example': "
           b'Permission denied\n', place))
print('%s %d - only the measured disconnected listing qualifies for transient refusal' %
      ('ok' if good else 'not ok', len(cases) + len(listing_cases) + 6))
bad += not good
reads = [(0, mount.PROBE['SPAN'])]
offsets = [0, mount.PROBE['SPAN'] // 2, mount.PROBE['SPAN'] - 1]
good = (not mount.valid_probe_seed('xfs', None, 0, b'ext4\t\n', True, reads, offsets) and
        mount.valid_probe_seed('xfs', None, 0, b'xfs\t\n', True, reads, offsets))
print('%s %d - mounted XFS seed requires the probe to report XFS' %
      ('ok' if good else 'not ok', len(cases) + len(listing_cases) + 7))
bad += not good
sampler = mount.TracedSampler('xfs', [(0, 4), (2, 6), (100, 102)], b'0 4\n2 4\n100 2\n')
chosen = [sampler.at(n) for n in range(8)]
good = (len(set(chosen)) == 8 and set(chosen) == set(range(6)) | {100, 101} and
        chosen == [mount.TracedSampler('xfs', [(0, 4), (2, 6), (100, 102)],
                                      b'0 4\n2 4\n100 2\n').at(n) for n in range(8)])
print('%s %d - timed gate walks every uniquely traced byte deterministically' %
      ('ok' if good else 'not ok', len(cases) + len(listing_cases) + 8))
bad += not good
good = (mount.gate_complete(2.0, 2, 1) and not mount.gate_complete(1.9, 2, 5) and
        not mount.gate_complete(2.0, 2, 0) and not mount.gate_complete(2.0, 2, True))
print('%s %d - timed gate refuses early exit or missing sample count' %
      ('ok' if good else 'not ok', len(cases) + len(listing_cases) + 9))
bad += not good
rows = [dict(fs=fs, seconds=3600.1, count=1, seed_sha256='a' * 64,
             trace_sha256='b' * 64) for fs, _ in mount.FILESYSTEMS]
good = (mount.gate_summary_ok(rows, 3600) and
        not mount.gate_summary_ok(rows[:-1], 3600) and
        not mount.gate_summary_ok(rows[:-1] + [dict(rows[0])], 3600) and
        not mount.gate_summary_ok(rows[:-1] + [dict(rows[-1], count=0)], 3600) and
        not mount.gate_summary_ok(rows[:-1] + [dict(rows[-1], seconds=3599.9)], 3600))
print('%s %d - gate summary requires every filesystem, full time and count' %
      ('ok' if good else 'not ok', len(cases) + len(listing_cases) + 10))
bad += not good
gate_script = module.parent.parent / 'hostile-mount-gate-linux.sh'
guard_env = dict(os.environ)
guard_env.pop('HOSTILE_MOUNT_GATE_DIAGNOSTIC', None)
short_env = dict(guard_env, HOSTILE_MOUNT_GATE_SECONDS='1')
early = subprocess.run(['sh', str(gate_script)], env=short_env,
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
zero = subprocess.run(['sh', str(gate_script)],
                      env=dict(guard_env, HOSTILE_MOUNT_GATE_SECONDS='0'),
                      stdout=subprocess.PIPE, stderr=subprocess.PIPE)
good = (early.returncode == 1 and b'shorter than 3600' in early.stderr and
        zero.returncode == 2 and b'duration must be positive' in zero.stderr)
print('%s %d - release gate refuses shortened or zero duration without diagnostic mode' %
      ('ok' if good else 'not ok', len(cases) + len(listing_cases) + 11))
bad += not good
with tempfile.TemporaryDirectory(prefix='hostile-setup-fixture.') as temp:
    scratch = pathlib.Path(temp)
    image = scratch / 'ext4-gate-0-1.img'
    trace = scratch / 'ext4.base.trace'
    binary = scratch / 'lklfuse-original'
    probe = scratch / 'probe-original'
    logfile = scratch / 'ext4-gate-0-1.mount.log'
    for path in (trace, binary, probe, logfile):
        path.write_bytes(path.name.encode())
    mount.preserve('ext4-gate-0-1', image, trace, binary, probe, logfile,
                   scratch, 1)
    kept = scratch / 'failures' / 'ext4-gate-0-1'
    good = (all((kept / name).is_file() for name in
                ('ext4.base.trace', 'lklfuse', 'probe',
                 'ext4-gate-0-1.mount.log', 'offset.txt')) and
            not (kept / 'replay.sh').exists())
    print('%s %d - failed image creation retains diagnostics without a broken replay' %
          ('ok' if good else 'not ok', len(cases) + len(listing_cases) + 12))
    bad += not good
print('1..%d' % (len(cases) + len(listing_cases) + 12))
raise SystemExit(bool(bad))
