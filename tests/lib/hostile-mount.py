#!/usr/bin/env python3
# platform: host-agnostic -- called by the Linux-only mounted-image driver
"""Bounded read-only lklfuse mounts of images mutated at actual probe reads.

usage: hostile-mount.py LKLFUSE PROBE SEEDDIR SCRATCH
Significant reds are kept in SCRATCH/failures and HOSTILE_KEEP when set.
"""
import hashlib
import json
import math
import os
import pathlib
import re
import runpy
import shutil
import signal
import subprocess
import sys
import time
import traceback

HERE = pathlib.Path(__file__).resolve().parent
PROBE = runpy.run_path(str(HERE / 'hostile-probe.py'))
SANITIZER = (b'AddressSanitizer', b'UndefinedBehaviorSanitizer', b'LeakSanitizer',
             b'runtime error:', b'DeadlySignal', b'SUMMARY:', b'BUG:', b'Oops:',
             b'Kernel panic', b'general protection fault', b'Call Trace:',
             b'KASAN:', b'UBSAN:', b'KMSAN:', b'KCSAN:', b'KFENCE:')
FILESYSTEMS = (('ext4', 'ext4'), ('btrfs', 'btrfs'), ('xfs', 'xfs'),
               ('ntfs', 'ntfs3'), ('f2fs', 'f2fs'), ('exfat', 'exfat'),
               ('vfat', 'vfat'), ('apfs', 'apfs'))


def digest(path):
    h = hashlib.sha256()
    with open(path, 'rb') as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def mounted(path):
    needle = (' ' + str(path) + ' ').encode()
    return needle in pathlib.Path('/proc/mounts').read_bytes()


def ext4_checksum_refusal(output):
    """Measured ext4 descriptor-checksum EUCLEAN, followed by clean LKL exit."""
    raw = output.splitlines()
    if (len(raw) < 6 or
            any(not re.fullmatch(rb'\[\s*[0-9.]+\] .+', line) for line in raw[:-5])):
        return False
    lines = [re.sub(rb'^\[\s*[0-9.]+\] ', b'', line) for line in raw]
    if lines[-6] != b'Run /init as init process':
        return False
    known_boot_noise = (b'lkl_pci lkl_pci: probe with driver lkl_pci failed with error -1',
                        b'Warning: unable to open an initial console.')
    diagnostic = rb'\b(?:warning|error|fail(?:ed|ure)?|denied|panic|oops|bug|corrupt|invalid)\b'
    if any(re.search(diagnostic, line, re.I) and line not in known_boot_noise
           for line in lines[:-6]):
        return False
    tail = lines[-5:]
    return (bool(re.fullmatch(rb'EXT4-fs \(vda\): ext4_check_descriptors: '
                              rb'Checksum for group [0-9]+ failed \([0-9]+!=[0-9]+\)', tail[0])) and
            tail[1:] == [b'EXT4-fs (vda): failed to initialize system zone (-117)',
                         b'EXT4-fs (vda): mount failed',
                         b"can't mount disk: Structure needs cleaning",
                         b'reboot: Restarting system'] and
            output.count(b"can't mount disk:") == 1)


def ext4_superblock_checksum_refusal(output):
    """Measured ext4 invalid-superblock-checksum ENODATA refusal."""
    raw = output.splitlines()
    if (len(raw) < 4 or
            any(not re.fullmatch(rb'\[\s*[0-9.]+\] .+', line) for line in raw[:-3])):
        return False
    lines = [re.sub(rb'^\[\s*[0-9.]+\] ', b'', line) for line in raw]
    if lines[-4] != b'Run /init as init process':
        return False
    known_boot_noise = (b'lkl_pci lkl_pci: probe with driver lkl_pci failed with error -1',
                        b'Warning: unable to open an initial console.')
    diagnostic = rb'\b(?:warning|error|fail(?:ed|ure)?|denied|panic|oops|bug|corrupt|invalid)\b'
    if any(re.search(diagnostic, line, re.I) and line not in known_boot_noise
           for line in lines[:-4]):
        return False
    return (lines[-3:] == [b'EXT4-fs (vda): VFS: Found ext4 filesystem with invalid '
                           b'superblock checksum.  Run e2fsck?',
                           b"can't mount disk: Not a data message",
                           b'reboot: Restarting system'] and
            output.count(b"can't mount disk:") == 1)


def ext4_orphan_extent_refusal(output):
    """Measured ext4 descriptor and orphan-extent EUCLEAN refusal on the timed gate."""
    raw = output.splitlines()
    if (len(raw) < 7 or
            any(not re.fullmatch(rb'\[\s*[0-9.]+\] .+', line) for line in raw[:-2])):
        return False
    lines = [re.sub(rb'^\[\s*[0-9.]+\] ', b'', line) for line in raw]
    if lines[-7] != b'Run /init as init process':
        return False
    known_boot_noise = (b'lkl_pci lkl_pci: probe with driver lkl_pci failed with error -1',
                        b'Warning: unable to open an initial console.')
    diagnostic = rb'\b(?:warning|error|fail(?:ed|ure)?|denied|panic|oops|bug|corrupt|invalid)\b'
    if any(re.search(diagnostic, line, re.I) and line not in known_boot_noise
           for line in lines[:-7]):
        return False
    descriptor = re.fullmatch(rb'EXT4-fs \(vda\): ext4_check_descriptors: '
                              rb'Checksum for group [0-9]+ failed \([0-9]+!=[0-9]+\)',
                              lines[-6])
    return (bool(descriptor) and
            lines[-5:] == [
                b'EXT4-fs error (device vda): ext4_ext_check_inode:523: inode #12: comm host1: '
                b'pblk 0 bad header/extent: invalid extent entries - magic f30a, entries 1, max 4(4), depth 0(0)',
                b'EXT4-fs (vda): get orphan inode failed',
                b'EXT4-fs (vda): mount failed',
                b"can't mount disk: Structure needs cleaning",
                b'reboot: Restarting system'] and
            output.count(b"can't mount disk:") == 1)


def ext4_group_bitmap_refusal(output):
    """Measured ext4 group-bitmap-out-of-group EUCLEAN refusal on the timed gate."""
    raw = output.splitlines()
    if (len(raw) < 5 or
            any(not re.fullmatch(rb'\[\s*[0-9.]+\] .+', line) for line in raw[:-2])):
        return False
    lines = [re.sub(rb'^\[\s*[0-9.]+\] ', b'', line) for line in raw]
    if lines[-5] != b'Run /init as init process':
        return False
    known_boot_noise = (b'lkl_pci lkl_pci: probe with driver lkl_pci failed with error -1',
                        b'Warning: unable to open an initial console.')
    diagnostic = rb'\b(?:warning|error|fail(?:ed|ure)?|denied|panic|oops|bug|corrupt|invalid)\b'
    if any(re.search(diagnostic, line, re.I) and line not in known_boot_noise
           for line in lines[:-5]):
        return False
    bitmap = re.fullmatch(rb'EXT4-fs \(vda\): ext4_check_descriptors: '
                          rb'(Block|Inode) bitmap for group [0-9]+ not in group '
                          rb'\(block [0-9]+\)!', lines[-4])
    return (bool(bitmap) and
            lines[-3:] == [
                b'EXT4-fs (vda): group descriptors corrupted!',
                b"can't mount disk: Structure needs cleaning",
                b'reboot: Restarting system'] and
            output.count(b"can't mount disk:") == 1)


def apfs_volume_super_refusal(output):
    """Measured pinned-APFS volume-superblock ENODATA refusal, with no mount."""
    raw = output.splitlines()
    if (len(raw) < 4 or
            any(not re.fullmatch(rb'\[\s*[0-9.]+\] .+', line) for line in raw[:-3])):
        return False
    lines = [re.sub(rb'^\[\s*[0-9.]+\] ', b'', line) for line in raw]
    if lines[-4] != b'Run /init as init process':
        return False
    known_boot_noise = (b'lkl_pci lkl_pci: probe with driver lkl_pci failed with error -1',
                        b'Warning: unable to open an initial console.')
    diagnostic = rb'\b(?:warning|error|fail(?:ed|ure)?|denied|panic|oops|bug|corrupt|invalid)\b'
    if any(re.search(diagnostic, line, re.I) and line not in known_boot_noise
           for line in lines[:-4]):
        return False
    return (lines[-3:] == [b'APFS (vda:0): inconsistent volume superblock '
                           b'(apfs_map_volume_super_bno:554)',
                           b"can't mount disk: Not a data message",
                           b'reboot: Restarting system'] and
            output.count(b"can't mount disk:") == 1)


def btrfs_checksum_refusal(output):
    """Measured pinned-Btrfs checksum EINVAL, with no extra daemon error."""
    raw = output.splitlines()
    if (len(raw) < 8 or
            any(not re.fullmatch(rb'\[\s*[0-9.]+\] .+', line) for line in raw[:-2])):
        return False
    lines = [re.sub(rb'^\[\s*[0-9.]+\] ', b'', line) for line in raw]
    if lines[-8] != b'Run /init as init process':
        return False
    known_boot_noise = (b'lkl_pci lkl_pci: probe with driver lkl_pci failed with error -1',
                        b'Warning: unable to open an initial console.')
    diagnostic = rb'\b(?:warning|error|fail(?:ed|ure)?|denied|panic|oops|bug|corrupt|invalid)\b'
    if any(re.search(diagnostic, line, re.I) and line not in known_boot_noise
           for line in lines[:-8]):
        return False
    device = re.fullmatch(rb'BTRFS: device fsid ([0-9a-f-]{36}) devid 1 transid [0-9]+ '
                          rb'/dev/0000fe00 \(254:0\) scanned by host1 \([0-9]+\)', lines[-7])
    return (bool(device) and
            lines[-6] == b'BTRFS info (device vda): first mount of filesystem ' + device.group(1) and
            lines[-5:] == [b'BTRFS info (device vda): using crc32c (crc32c-lib) checksum algorithm',
                           b'BTRFS error (device vda): superblock checksum mismatch',
                           b'BTRFS error (device vda): open_ctree failed: -22',
                           b"can't mount disk: Invalid argument",
                           b'reboot: Restarting system'] and
            output.count(b"can't mount disk:") == 1)


def xfs_hex_dump_128(lines):
    """Match an exact 8-line (128-byte) XFS corrupted metadata hex dump."""
    return (len(lines) == 8 and
            all(bool(re.fullmatch(rb'%08x: (?:[0-9a-f]{2} ){16} [\x20-\x7e]{16}' % (i * 16),
                                  line))
                for i, line in enumerate(lines)))


def xfs_sb_crc_refusal(output):
    """Measured XFS superblock CRC EUCLEAN refusal on the timed gate."""
    raw = output.splitlines()
    if (len(raw) < 15 or
            any(not re.fullmatch(rb'\[\s*[0-9.]+\] .+', line) for line in raw[:-2])):
        return False
    lines = [re.sub(rb'^\[\s*[0-9.]+\] ', b'', line) for line in raw]
    if lines[-15] != b'Run /init as init process':
        return False
    known_boot_noise = (b'lkl_pci lkl_pci: probe with driver lkl_pci failed with error -1',
                        b'Warning: unable to open an initial console.')
    diagnostic = rb'\b(?:warning|error|fail(?:ed|ure)?|denied|panic|oops|bug|corrupt|invalid)\b'
    if any(re.search(diagnostic, line, re.I) and line not in known_boot_noise
           for line in lines[:-15]):
        return False
    crc = re.fullmatch(rb'XFS \(vda\): Metadata CRC error detected at '
                       rb'xfs_sb_read_verify\+0x[0-9a-f]+/0x[0-9a-f]+, xfs_sb block 0x0 ?',
                       lines[-14])
    return (bool(crc) and
            lines[-13:-11] == [b'XFS (vda): Unmount and run xfs_repair',
                               b'XFS (vda): First 128 bytes of corrupted metadata buffer:'] and
            xfs_hex_dump_128(lines[-11:-3]) and
            lines[-3:] == [b'XFS (vda): SB validate failed with error -74.',
                           b"can't mount disk: Structure needs cleaning",
                           b'reboot: Restarting system'] and
            output.count(b"can't mount disk:") == 1)


def xfs_inobt_crc_refusal(output):
    """Measured XFS inode-btree CRC EUCLEAN refusal on the timed gate."""
    raw = output.splitlines()
    if (len(raw) < 18 or
            any(not re.fullmatch(rb'\[\s*[0-9.]+\] .+', line) for line in raw[:-2])):
        return False
    lines = [re.sub(rb'^\[\s*[0-9.]+\] ', b'', line) for line in raw]
    if lines[-18] != b'Run /init as init process':
        return False
    known_boot_noise = (b'lkl_pci lkl_pci: probe with driver lkl_pci failed with error -1',
                        b'Warning: unable to open an initial console.')
    diagnostic = rb'\b(?:warning|error|fail(?:ed|ure)?|denied|panic|oops|bug|corrupt|invalid)\b'
    if any(re.search(diagnostic, line, re.I) and line not in known_boot_noise
           for line in lines[:-18]):
        return False
    mount = re.fullmatch(
        rb'XFS \(vda\): Mounting V5 Filesystem '
        rb'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}',
        lines[-17])
    crc = re.fullmatch(
        rb'XFS \(vda\): Metadata CRC error detected at '
        rb'xfs_inobt_read_verify\+0x[0-9a-f]+/0x[0-9a-f]+, xfs_inobt block 0x[0-9a-f]+ ?',
        lines[-16])
    io_err = re.fullmatch(
        rb'XFS \(vda\): metadata I/O error in '
        rb'"xfs_btree_read_buf_block\+0x[0-9a-f]+/0x[0-9a-f]+" '
        rb'at daddr 0x[0-9a-f]+ len [0-9]+ error 74',
        lines[-5])
    inode_err = re.fullmatch(
        rb'XFS \(vda\): Failed to read root inode 0x[0-9a-f]+, error 117',
        lines[-4])
    return (bool(mount) and
            bool(crc) and
            lines[-15:-13] == [b'XFS (vda): Unmount and run xfs_repair',
                               b'XFS (vda): First 128 bytes of corrupted metadata buffer:'] and
            xfs_hex_dump_128(lines[-13:-5]) and
            bool(io_err) and
            bool(inode_err) and
            lines[-3:] == [b'XFS (vda): Uncorrected metadata errors detected; please run xfs_repair.',
                           b"can't mount disk: Structure needs cleaning",
                           b'reboot: Restarting system'] and
            output.count(b"can't mount disk:") == 1)


def xfs_agi_crc_refusal(output):
    """Measured XFS AGI CRC EUCLEAN refusal on the timed gate."""
    raw = output.splitlines()
    if (len(raw) < 19 or
            any(not re.fullmatch(rb'\[\s*[0-9.]+\] .+', line) for line in raw[:-2])):
        return False
    lines = [re.sub(rb'^\[\s*[0-9.]+\] ', b'', line) for line in raw]
    if lines[-19] != b'Run /init as init process':
        return False
    known_boot_noise = (b'lkl_pci lkl_pci: probe with driver lkl_pci failed with error -1',
                        b'Warning: unable to open an initial console.')
    diagnostic = rb'\b(?:warning|error|fail(?:ed|ure)?|denied|panic|oops|bug|corrupt|invalid)\b'
    if any(re.search(diagnostic, line, re.I) and line not in known_boot_noise
           for line in lines[:-19]):
        return False
    mount = re.fullmatch(
        rb'XFS \(vda\): Mounting V5 Filesystem '
        rb'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}',
        lines[-18])
    crc = re.fullmatch(
        rb'XFS \(vda\): Metadata CRC error detected at '
        rb'xfs_agi_read_verify\+0x[0-9a-f]+/0x[0-9a-f]+, xfs_agi block 0x[0-9a-f]+ ?',
        lines[-17])
    io_err = re.fullmatch(
        rb'XFS \(vda\): metadata I/O error in '
        rb'"xfs_read_agi\+0x[0-9a-f]+/0x[0-9a-f]+" '
        rb'at daddr 0x[0-9a-f]+ len [0-9]+ error 74',
        lines[-6])
    imap_err = re.fullmatch(
        rb'XFS \(vda\): xfs_imap_lookup: xfs_ialloc_read_agi\(\) returned error -117, agno [0-9]+',
        lines[-5])
    inode_err = re.fullmatch(
        rb'XFS \(vda\): Failed to read root inode 0x[0-9a-f]+, error 117',
        lines[-4])
    return (bool(mount) and
            bool(crc) and
            lines[-16:-14] == [b'XFS (vda): Unmount and run xfs_repair',
                               b'XFS (vda): First 128 bytes of corrupted metadata buffer:'] and
            xfs_hex_dump_128(lines[-14:-6]) and
            bool(io_err) and
            bool(imap_err) and
            bool(inode_err) and
            lines[-3:] == [b'XFS (vda): Uncorrected metadata errors detected; please run xfs_repair.',
                           b"can't mount disk: Structure needs cleaning",
                           b'reboot: Restarting system'] and
            output.count(b"can't mount disk:") == 1)


def xfs_dinode_corruption_refusal(output):
    """Measured XFS dinode metadata-corruption EUCLEAN refusal on the timed gate."""
    raw = output.splitlines()
    if (len(raw) < 16 or
            any(not re.fullmatch(rb'\[\s*[0-9.]+\] .+', line) for line in raw[:-2])):
        return False
    lines = [re.sub(rb'^\[\s*[0-9.]+\] ', b'', line) for line in raw]
    if lines[-16] != b'Run /init as init process':
        return False
    known_boot_noise = (b'lkl_pci lkl_pci: probe with driver lkl_pci failed with error -1',
                        b'Warning: unable to open an initial console.')
    diagnostic = rb'\b(?:warning|error|fail(?:ed|ure)?|denied|panic|oops|bug|corrupt|invalid)\b'
    if any(re.search(diagnostic, line, re.I) and line not in known_boot_noise
           for line in lines[:-16]):
        return False
    mount = re.fullmatch(
        rb'XFS \(vda\): Mounting V5 Filesystem '
        rb'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}',
        lines[-15])
    corrupt = re.fullmatch(
        rb'XFS \(vda\): Metadata corruption detected at '
        rb'xfs_dinode_verify\+0x[0-9a-f]+/0x[0-9a-f]+, inode 0x[0-9a-f]+ dinode ?',
        lines[-14])
    inode_err = re.fullmatch(
        rb'XFS \(vda\): Failed to read root inode 0x[0-9a-f]+, error 117',
        lines[-3])
    return (bool(mount) and
            bool(corrupt) and
            lines[-13:-11] == [b'XFS (vda): Unmount and run xfs_repair',
                               b'XFS (vda): First 128 bytes of corrupted metadata buffer:'] and
            xfs_hex_dump_128(lines[-11:-3]) and
            bool(inode_err) and
            lines[-2:] == [b"can't mount disk: Structure needs cleaning",
                           b'reboot: Restarting system'] and
            output.count(b"can't mount disk:") == 1)


def ntfs_meta_refusal(output):
    """Measured NTFS3 metadata-inode ($LogFile ENOENT, $BadClus EINVAL) refusals."""
    raw = output.splitlines()
    if (len(raw) < 5 or
            any(not re.fullmatch(rb'\[\s*[0-9.]+\] .+', line) for line in raw[:-2])):
        return False
    lines = [re.sub(rb'^\[\s*[0-9.]+\] ', b'', line) for line in raw]
    if lines[-5] != b'Run /init as init process':
        return False
    known_boot_noise = (b'lkl_pci lkl_pci: probe with driver lkl_pci failed with error -1',
                        b'Warning: unable to open an initial console.')
    diagnostic = rb'\b(?:warning|error|fail(?:ed|ure)?|denied|panic|oops|bug|corrupt|invalid)\b'
    if any(re.search(diagnostic, line, re.I) and line not in known_boot_noise
           for line in lines[:-5]):
        return False
    measured = (
        [b'ntfs3(vda): ino=2, mi_enum_attr',
         b'ntfs3(vda): Failed to load $LogFile (-2).',
         b"can't mount disk: No such file or directory",
         b'reboot: Restarting system'],
        [b'ntfs3(vda): ino=8, mi_enum_attr',
         b'ntfs3(vda): Failed to load $BadClus (-22).',
         b"can't mount disk: Invalid argument",
         b'reboot: Restarting system'],
    )
    return lines[-4:] in measured and output.count(b"can't mount disk:") == 1


def ntfs_direct_load_refusal(output):
    """Measured NTFS3 direct metadata load ($Bitmap ENOENT, $BadClus EINVAL) refusals."""
    raw = output.splitlines()
    if (len(raw) < 4 or
            any(not re.fullmatch(rb'\[\s*[0-9.]+\] .+', line) for line in raw[:-2])):
        return False
    lines = [re.sub(rb'^\[\s*[0-9.]+\] ', b'', line) for line in raw]
    if lines[-4] != b'Run /init as init process':
        return False
    known_boot_noise = (b'lkl_pci lkl_pci: probe with driver lkl_pci failed with error -1',
                        b'Warning: unable to open an initial console.')
    diagnostic = rb'\b(?:warning|error|fail(?:ed|ure)?|denied|panic|oops|bug|corrupt|invalid)\b'
    if any(re.search(diagnostic, line, re.I) and line not in known_boot_noise
           for line in lines[:-4]):
        return False
    measured = (
        [b'ntfs3(vda): Failed to load $Bitmap (-2).',
         b"can't mount disk: No such file or directory",
         b'reboot: Restarting system'],
        [b'ntfs3(vda): Failed to load $BadClus (-22).',
         b"can't mount disk: Invalid argument",
         b'reboot: Restarting system'],
    )
    return lines[-3:] in measured and output.count(b"can't mount disk:") == 1


def ntfs_secure_refusal(output):
    """Measured NTFS3 $Secure EINVAL refusal on the timed gate."""
    raw = output.splitlines()
    if (len(raw) < 6 or
            any(not re.fullmatch(rb'\[\s*[0-9.]+\] .+', line) for line in raw[:-2])):
        return False
    lines = [re.sub(rb'^\[\s*[0-9.]+\] ', b'', line) for line in raw]
    if lines[-6] != b'Run /init as init process':
        return False
    known_boot_noise = (b'lkl_pci lkl_pci: probe with driver lkl_pci failed with error -1',
                        b'Warning: unable to open an initial console.')
    diagnostic = rb'\b(?:warning|error|fail(?:ed|ure)?|denied|panic|oops|bug|corrupt|invalid)\b'
    if any(re.search(diagnostic, line, re.I) and line not in known_boot_noise
           for line in lines[:-6]):
        return False
    return (lines[-5:] == [b'ntfs3(vda): ino=9, mi_enum_attr',
                           b'ntfs3(vda): Failed to load $Secure (-22).',
                           b'ntfs3(vda): Failed to initialize $Secure (-22).',
                           b"can't mount disk: Invalid argument",
                           b'reboot: Restarting system'] and
            output.count(b"can't mount disk:") == 1)


def refusal_daemon_auto_detach(output, mountpoint):
    """Remove only the measured same-path already-gone daemon line."""
    suffix = b'umount: ' + os.fsencode(mountpoint) + b': not mounted.\n'
    return output[:-len(suffix)] if output.endswith(suffix) else output


def cleanup_ok(code, output, mountpoint, allow_auto_detach):
    """Distinguish successful cleanup from the two measured already-gone races."""
    if code is None:
        return output == b''
    if code == 0 and output == b'':
        return True
    if not allow_auto_detach or mountpoint is None:
        return False
    path = os.fsencode(mountpoint)
    return ((code > 0 and output == b'fusermount3: failed to unmount ' +
             path + b': Invalid argument\n') or
            (code == 0 and output == b'umount: ' + path + b': not mounted.\n'))


def classify(code, mounted, listed, timed_out, clean, output, read_ok=False,
             disconnected=False, fs=None, listing_output=b'', listing_status=None,
             cleanup_output=b'', cleanup_code=None, mountpoint=None):
    if not clean:
        return 'image changed or FUSE mount remained'
    if timed_out:
        return 'mount, listing, or unmount timed out'
    if any(mark in output + listing_output + cleanup_output for mark in SANITIZER):
        return 'sanitizer report'
    if code is None:
        return 'daemon did not exit'
    if code < 0:
        return 'daemon died by signal %d' % -code
    valid_disconnect = (mounted and disconnected and not read_ok and
                        mountpoint is not None and
                        disconnected_listing(listing_status, listing_output, mountpoint))
    valid_auto_detach = (mounted and not listed and not disconnected and
                         cleanup_code is None and cleanup_output == b'' and
                         empty_mountpoint_listing(listing_status, listing_output))
    if not cleanup_ok(cleanup_code, cleanup_output, mountpoint, valid_disconnect):
        return 'unmount failed or emitted unexpected output'
    refusal_output = (refusal_daemon_auto_detach(output, mountpoint)
                      if fs in ('ext4', 'btrfs', 'apfs', 'xfs', 'ntfs3') and valid_disconnect else output)
    refusal_allowed = not mounted or valid_disconnect or valid_auto_detach
    if (code == 1 and fs == 'btrfs' and refusal_allowed and
            btrfs_checksum_refusal(refusal_output)):
        return None
    if (code == 1 and fs == 'ext4' and refusal_allowed and
            (ext4_checksum_refusal(refusal_output) or
             ext4_superblock_checksum_refusal(refusal_output) or
             ext4_orphan_extent_refusal(refusal_output) or
             ext4_group_bitmap_refusal(refusal_output))):
        return None
    if (code == 1 and fs == 'apfs' and refusal_allowed and
            apfs_volume_super_refusal(refusal_output)):
        return None
    if (code == 1 and fs == 'xfs' and refusal_allowed and
            (xfs_sb_crc_refusal(refusal_output) or
             xfs_inobt_crc_refusal(refusal_output) or
             xfs_agi_crc_refusal(refusal_output) or
             xfs_dinode_corruption_refusal(refusal_output))):
        return None
    if (code == 1 and fs == 'ntfs3' and refusal_allowed and
            (ntfs_meta_refusal(refusal_output) or
             ntfs_direct_load_refusal(refusal_output) or
             ntfs_secure_refusal(refusal_output))):
        return None
    if b"can't mount disk:" in output:
        return 'daemon reported an unverified mount refusal'
    if mounted:
        if not listed:
            return 'mounted image gave neither a listing nor a named error'
        if code != 0:
            return 'mounted daemon exited %d' % code
    else:
        return 'image neither mounted nor gave the measured parser refusal'
    return None


def listing_named(status, output, mountpoint):
    if status == 0:
        lines = output.splitlines()
        return (len(lines) >= 3 and bool(re.fullmatch(rb'total [0-9]+', lines[0])) and
                sum(line.endswith(b' .') for line in lines[1:]) == 1 and
                sum(line.endswith(b' ..') for line in lines[1:]) == 1 and
                not any(line.startswith(b'ls:') for line in lines[1:]))
    if status not in (1, 2):
        return False
    path = re.escape(os.fsencode(mountpoint))
    named = re.compile(rb"^ls: (?:cannot access|cannot open directory|reading directory) '" +
                       path + rb"(?:/[^']*)?': .+$")
    lines = output.splitlines()
    return bool(lines) and all(named.match(line) for line in lines)


def disconnected_listing(status, output, mountpoint):
    expected = (b"ls: cannot access '" + os.fsencode(mountpoint) +
                b"': Transport endpoint is not connected\n")
    return status in (1, 2) and output == expected


def empty_mountpoint_listing(status, output):
    if status != 0:
        return False
    lines = output.splitlines()
    if len(lines) != 3 or not re.fullmatch(rb'total [0-9]+', lines[0]):
        return False
    entry = rb'd[rwxstST-]{9}[.+@]?\s+[0-9]+\s+\S+\s+\S+\s+[0-9]+\s+\S+\s+\S+\s+\S+\s+'
    return (bool(re.fullmatch(entry + rb'\.', lines[1])) and
            bool(re.fullmatch(entry + rb'\.\.', lines[2])))


def mountpoint_for(scratch, name):
    return pathlib.Path('/tmp') / ('hostile-mnt-' + scratch.name + '-' + name)


def select_offsets(fs, selected):
    if len(selected) < 3:
        return []
    return selected[:2] + selected[-2:] if len(selected) >= 4 else selected


def valid_probe_seed(fs, reason, code, output, unchanged, reads, offsets):
    return PROBE['baseline_good'](fs, reason, code, output, unchanged, reads, offsets)


class TracedSampler:
    """Repeatable walk over every byte returned by a valid probe read trace."""
    def __init__(self, fs, reads, trace):
        merged = []
        for first, end in sorted(reads):
            if first < 0 or end <= first:
                raise ValueError('invalid traced read range')
            if merged and first <= merged[-1][1]:
                merged[-1] = (merged[-1][0], max(end, merged[-1][1]))
            else:
                merged.append((first, end))
        self.ranges = merged
        self.size = sum(end - first for first, end in merged)
        if not self.size:
            raise ValueError('no traced bytes to mutate')
        key = hashlib.sha256(fs.encode('ascii') + b'\0' + trace).digest()
        self.start = int.from_bytes(key[:8], 'big') % self.size
        self.stride = int.from_bytes(key[8:16], 'big') % self.size or 1
        while math.gcd(self.stride, self.size) != 1:
            self.stride = self.stride % self.size + 1

    def at(self, ordinal):
        if type(ordinal) is not int or ordinal < 0:
            raise ValueError('invalid mutation ordinal')
        index = (self.start + ordinal * self.stride) % self.size
        for first, end in self.ranges:
            length = end - first
            if index < length:
                return first + index
            index -= length
        raise AssertionError('traced-byte index escaped ranges')


def gate_complete(elapsed, required_seconds, count):
    return (type(count) is int and count > 0 and
            type(required_seconds) is int and required_seconds > 0 and
            type(elapsed) in (int, float) and math.isfinite(elapsed) and
            elapsed >= required_seconds)


def gate_summary_ok(rows, required_seconds):
    expected = {fs for fs, _ in FILESYSTEMS}
    return (isinstance(rows, list) and len(rows) == len(expected) and
            all(isinstance(row, dict) and row.get('fs') in expected and
                gate_complete(row.get('seconds'), required_seconds, row.get('count')) and
                all(isinstance(row.get(key), str) and
                    re.fullmatch(r'[0-9a-f]{64}', row[key])
                    for key in ('seed_sha256', 'trace_sha256'))
                for row in rows) and
            {row['fs'] for row in rows} == expected)


def run_mount(binary, image, fs, scratch, name, require_mount=False):
    mountpoint = mountpoint_for(scratch, name)
    mountpoint.mkdir(mode=0o755)
    mountpoint.chmod(0o755)  # fusermount3 under Ubuntu AppArmor needs this.
    logfile = scratch / (name + '.mount.log')
    started = digest(image)
    seen = listed = timed_out = read_ok = disconnected = False
    code = listing_status = cleanup_code = None
    listing_output = cleanup_output = b''
    with open(logfile, 'wb', buffering=0) as log:
        process = subprocess.Popen([str(binary), '-f', '-o', 'type=%s,ro' % fs,
                                    str(image), str(mountpoint)],
                                   stdout=log, stderr=subprocess.STDOUT,
                                   start_new_session=True)
        try:
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                if mounted(mountpoint):
                    seen = True
                    break
                if process.poll() is not None:
                    break
                time.sleep(0.1)
            else:
                timed_out = True
            if seen:
                try:
                    read = subprocess.run(['ls', '-la', str(mountpoint)],
                                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                          timeout=5, env=dict(os.environ, LC_ALL='C'))
                    listing_status = read.returncode
                    listing_output = read.stdout
                    read_ok = read.returncode == 0
                    listed = listing_named(read.returncode, read.stdout, mountpoint)
                    disconnected = disconnected_listing(read.returncode, read.stdout, mountpoint)
                except subprocess.TimeoutExpired as e:
                    timed_out = True
                    listing_output = (e.stdout or b'') + b'\nlisting timed out\n'
        finally:
            if seen and not mounted(mountpoint):
                listed = False
            if mounted(mountpoint):
                try:
                    unmount = subprocess.run(['fusermount3', '-uz', str(mountpoint)],
                                             stdout=subprocess.PIPE,
                                             stderr=subprocess.STDOUT, timeout=5)
                    cleanup_code = unmount.returncode
                    cleanup_output = unmount.stdout
                except subprocess.TimeoutExpired as e:
                    timed_out = True
                    cleanup_output = (e.stdout or b'') + b'\nunmount timed out\n'
            try:
                code = process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                timed_out = True
                try:
                    os.killpg(process.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                try:
                    code = process.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    try:
                        os.killpg(process.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    try:
                        code = process.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        code = None
    left = mounted(mountpoint)
    if not left:
        mountpoint.rmdir()
    output = logfile.read_bytes()
    with open(logfile, 'ab') as log:
        log.write(listing_output)
        log.write(cleanup_output)
        if cleanup_code not in (None, 0):
            log.write(b'\nunmount returned nonzero\n')
    reason = classify(code, seen, listed, timed_out, digest(image) == started and not left,
                      output, read_ok=read_ok, disconnected=disconnected, fs=fs,
                      listing_output=listing_output, listing_status=listing_status,
                      cleanup_output=cleanup_output, cleanup_code=cleanup_code,
                      mountpoint=mountpoint)
    if require_mount and not seen and reason is None:
        reason = 'valid seed was refused before mounting'
    return reason, logfile


def safe_mount(binary, image, fs, scratch, name, require_mount=False):
    """An unexpected harness error is a retained red, never a missing TAP row."""
    try:
        return run_mount(binary, image, fs, scratch, name, require_mount)
    except Exception:
        logfile = scratch / (name + '.mount.log')
        with open(logfile, 'ab') as log:
            log.write(('\nhostile mount harness exception:\n' + traceback.format_exc()).encode())
        mountpoint = mountpoint_for(scratch, name)
        if mounted(mountpoint):
            try:
                subprocess.run(['fusermount3', '-uz', str(mountpoint)], timeout=5,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            except (OSError, subprocess.TimeoutExpired):
                pass
        if not mounted(mountpoint):
            try:
                mountpoint.rmdir()
            except OSError:
                pass
        return 'mount harness exception (see retained log)', logfile


def preserve(name, image, trace, binary, probe, logfile, scratch, offset):
    folder = scratch / 'failures' / name
    folder.mkdir(parents=True, exist_ok=True)
    for src in (image, trace, binary, probe, logfile):
        if src.exists():
            shutil.copy2(src, folder / ({str(binary): 'lklfuse', str(probe): 'probe'}.get(str(src), src.name)))
    (folder / 'offset.txt').write_text(str(offset) + '\n')
    if (folder / image.name).is_file():
        replay = folder / 'replay.sh'
        source_fs = name.split('-', 1)[0]
        fs = dict(FILESYSTEMS)[source_fs]
        replay.write_text('#!/bin/sh\nset -eu\nD=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)\n'
                          'PROBE_TRACE="$D/replayed.trace" timeout 5 "$D/probe" "$D/%s" || :\n'
                          'M=$(mktemp -d /tmp/hostile-replay.XXXXXX)\n'
                          'chmod 755 "$M"\n'
                          "trap 'fusermount3 -uz \"$M\" 2>/dev/null || :; rmdir \"$M\" 2>/dev/null || :' EXIT\n"
                          'timeout 15 "$D/lklfuse" -f -o type=%s,ro "$D/%s" "$M" &\n'
                          'p=$!; sleep 2; timeout 5 ls -la "$M" || :\n'
                          'fusermount3 -uz "$M" 2>/dev/null || :\nwait "$p"\n' % (image.name, fs, image.name))
        replay.chmod(0o700)
    external = os.environ.get('HOSTILE_KEEP')
    if external:
        target = pathlib.Path(external) / name
        target.mkdir(parents=True, exist_ok=True)
        for src in folder.iterdir():
            shutil.copy2(src, target / src.name)
        folder = target
    if (folder / 'replay.sh').is_file():
        print('# REPLAY: sh %s' % (folder / 'replay.sh'), flush=True)
    else:
        print('# RETAINED: %s (mutation image missing; setup failure)' % folder,
              flush=True)


def main(argv):
    gate = len(argv) == 7 and argv[5] == '--gate-seconds'
    if len(argv) != 5 and not gate:
        print(__doc__, file=sys.stderr)
        return 2
    seconds = None
    if gate:
        if not argv[6].isdecimal() or int(argv[6]) < 1:
            print('hostile-mount: gate duration must be positive whole seconds', file=sys.stderr)
            return 2
        seconds = int(argv[6])
    binary, probe, seeds, scratch = map(pathlib.Path, argv[1:5])
    if not binary.is_file() or not probe.is_file():
        print('not ok - lklfuse or sanitized probe binary missing')
        return 1
    count = failed = 0
    gate_rows = []

    def check(good, label):
        nonlocal count, failed
        count += 1
        print('%s %d - %s' % ('ok' if good else 'not ok', count, label), flush=True)
        failed += not good

    for fs, opt in FILESYSTEMS:
        source = seeds / (fs + '.img')
        original = digest(source)
        trace = scratch / (fs + '.base.trace')
        reason, output, code = PROBE['probe'](probe, source, trace)
        try:
            reads = PROBE['ranges'](trace, source.stat().st_size)
            selected = PROBE['samples'](reads)
            offsets = select_offsets(fs, selected)
        except (OSError, ValueError) as e:
            reads, offsets = [], []
            reason = reason or str(e)
        baseline = valid_probe_seed(fs, reason, code, output, digest(source) == original,
                                    reads, offsets)
        if not baseline:
            logfile = scratch / (fs + '.probe.log')
            logfile.write_bytes(output + ('\nreason: %s\n' % (reason or 'missing traced mutation bytes')).encode())
            preserve(fs + '-probe-baseline', source, trace, binary, probe, logfile, scratch, 'baseline')
        check(baseline, '%s: probe supplied traced mutation bytes' % fs)
        if not baseline:
            if gate:
                break
            continue
        original_mode = source.stat().st_mode & 0o777
        source.chmod(0o444)
        try:
            reason, logfile = safe_mount(binary, source, opt, scratch, fs + '-baseline', require_mount=True)
        finally:
            source.chmod(original_mode)
        if reason:
            preserve(fs + '-baseline', source, trace, binary, probe, logfile, scratch, 'baseline')
        check(reason is None and digest(source) == original,
              '%s: valid seed mounts read-only and lists within the limit%s' % (fs, ': ' + reason if reason else ''))
        if reason:
            if gate:
                break
            continue
        if gate:
            sampler = TracedSampler(fs, reads, trace.read_bytes())
            began = time.monotonic()
            trials = 0
            while trials == 0 or time.monotonic() - began < seconds:
                offset = sampler.at(trials)
                name = '%s-gate-%d-%d' % (fs, trials, offset)
                image = scratch / (name + '.img')
                logfile = scratch / (name + '.mount.log')
                try:
                    subprocess.run(['cp', '--sparse=always', str(source), str(image)], check=True)
                    image.chmod(0o644)
                    with open(image, 'r+b', buffering=0) as stream:
                        stream.seek(offset)
                        old = stream.read(1)
                        if len(old) != 1:
                            raise ValueError('traced mutation offset escaped image')
                        stream.seek(offset)
                        stream.write(bytes([old[0] ^ (1 << (trials % 8))]))
                    image.chmod(0o444)
                    before = digest(image)
                    reason, logfile = safe_mount(binary, image, opt, scratch, name)
                    if reason or digest(image) != before or digest(source) != original:
                        raise RuntimeError(reason or 'image changed during read-only mount')
                except Exception as error:
                    with open(logfile, 'ab') as log:
                        log.write(('\ngate trial failed: %s\n' % error).encode())
                    preserve(name, image, trace, binary, probe, logfile, scratch, offset)
                    check(False, '%s: timed mutation %d at traced byte %d: %s' %
                          (fs, trials, offset, error))
                    break
                image.unlink()
                trials += 1
            elapsed = time.monotonic() - began
            complete = gate_complete(elapsed, seconds, trials) and trials > 0 and not image.exists()
            if complete and not reason:
                gate_rows.append(dict(fs=fs, seconds=elapsed, count=trials,
                                      seed_sha256=original, trace_sha256=digest(trace)))
                check(True, '%s: timed mounted mutations ran %.3f s, %d trials' %
                      (fs, elapsed, trials))
            else:
                check(False, '%s: timed mounted mutations stopped after %.3f s, %d trials' %
                      (fs, elapsed, trials))
                break
            continue
        for index, offset in enumerate(offsets):
            name = '%s-%d' % (fs, offset)
            image = scratch / (name + '.img')
            subprocess.run(['cp', '--sparse=always', str(source), str(image)], check=True)
            image.chmod(0o644)
            with open(image, 'r+b', buffering=0) as stream:
                stream.seek(offset)
                old = stream.read(1)
                stream.seek(offset)
                stream.write(bytes([old[0] ^ (1 << (index % 8))]))
            image.chmod(0o444)
            before = digest(image)
            reason, logfile = safe_mount(binary, image, opt, scratch, name)
            good = reason is None and digest(image) == before and digest(source) == original
            if not good:
                preserve(name, image, trace, binary, probe, logfile, scratch, offset)
            check(good, '%s: read-byte mutation %d has no crash, hang or write%s' %
                  (fs, offset, ': ' + reason if reason else ''))
            image.unlink()
    if gate:
        summary = scratch / 'gate-summary.json'
        summary.write_text(json.dumps(gate_rows, sort_keys=True, indent=2) + '\n')
        check(gate_summary_ok(gate_rows, seconds),
              'timed gate has full duration and counts for all eight filesystems')
    print('1..%d' % count)
    return bool(failed)


if __name__ == '__main__':
    sys.exit(main(sys.argv))
