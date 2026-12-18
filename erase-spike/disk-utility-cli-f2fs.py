#!/usr/bin/python
"""Run the recorder controls and one guarded real CLI Erase."""
import os
import re
import subprocess
import sys

binding = __import__('disk-utility-identity')
writer = __import__('boot-writer')
controls = __import__('test-boot-writer')


def replace(name, before):
    if os.environ['LINUXFS_GUI_ERASE_MODE'] != 'btrfs':
        sys.exit('unexpected replacement format')
    device = '/dev/' + name + 's1'
    raw = '/dev/r' + name + 's1'
    scratch = binding.scratch
    registry = scratch.registry_id(name + 's1')

    def verify():
        if binding.identity() != before or scratch.registry_id(name + 's1') != registry:
            sys.exit('scratch or slice identity changed')
        rows = subprocess.check_output(['/usr/sbin/gpt', '-r', 'show', '/dev/' + name]).splitlines()
        parts = [row for row in rows if 'GPT part -' in row]
        if len(parts) != 1 or not re.match(
                r'^\s*40\s+524208\s+1\s+GPT part - 0FC63DAF-8483-4772-8E79-3D69D8477DE4\s*$', parts[0]):
            sys.exit('unexpected prior GPT')
        info = scratch.probe.plist(['/usr/sbin/diskutil', 'info', '-plist', device])
        if (info.get('ParentWholeDisk') != name or info.get('DeviceNode') != device or
                info.get('TotalSize') != 268394496):
            sys.exit('unexpected prior slice')
        return info.get('MountPoint')

    if verify():
        subprocess.check_call(['/usr/sbin/diskutil', 'unmount', device])
    if verify():
        sys.exit('prior slice still mounted')
    with os.fdopen(os.open(raw, os.O_RDONLY | os.O_NOFOLLOW), 'rb') as source:
        for pos in (65536, 67108864):
            source.seek(pos)
            block = source.read(4096)
            if len(block) != 4096 or block[64:72] != '_BHRfS_M' or block[299:308] != 'PREVIOUS\0':
                sys.exit('prior Btrfs headers missing')
    if verify():
        sys.exit('prior slice remounted')
    if os.environ['LINUXFS_ERASE_TRANSPORT'] == 'volume':
        return subprocess.call(['/usr/sbin/diskutil', 'eraseVolume', 'btrfs', 'SPIKETEST', device],
                               stdin=open('/dev/null'), close_fds=True)
    adapter = '/System/Library/Filesystems/macfuse_btrfs.fs/Contents/Resources/newfs_linuxfs_btrfs'
    subprocess.check_call([adapter, '-v', 'SPIKETEST', raw], stdin=open('/dev/null'), close_fds=True)
    verify()
    print('Replaced PREVIOUS via installed adapter on ' + raw)
    return 0


def run(receipt_path):
    personalities = {'ext4': 'ext4', 'ntfs': 'NTFS-linuxfs', 'f2fs': 'F2FS', 'btrfs': 'btrfs'}
    personality = personalities[os.environ['LINUXFS_GUI_ERASE_MODE']]

    def checked_writer(expected, callback):
        return writer.authorize(expected, callback, marker_offset=18432)

    before = binding.identity()
    match = re.match(r'^scratch=(disk[0-9]+) registry=(0x[0-9a-f]+) ', before)
    if not match:
        sys.exit('invalid scratch identity')
    expected = match.groups()
    controls.exercise(checked_writer, marker_offset=18432)
    if binding.identity() != before:
        sys.exit('fixed scratch changed during recorder controls')
    with open(receipt_path, 'w') as receipt:
        receipt.write(before + '\n')

    def erase(name):
        if binding.identity() != before:
            sys.exit('fixed scratch changed immediately before CLI Erase')
        transport = os.environ['LINUXFS_ERASE_TRANSPORT']
        if transport in ('direct','volume'):
            return replace(name, before)
        if transport != 'cli':
            sys.exit('unexpected CLI transport')
        return subprocess.call(['/usr/sbin/diskutil', 'eraseDisk', personality, 'SPIKETEST', 'GPT', '/dev/' + name],
                               stdin=open('/dev/null'), close_fds=True)

    return checked_writer(expected, erase)


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('usage: disk-utility-cli-f2fs.py SCRATCH-RECEIPT')
    sys.exit(run(sys.argv[1]))
