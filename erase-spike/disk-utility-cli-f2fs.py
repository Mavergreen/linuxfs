#!/usr/bin/python
"""Run the recorder controls and one guarded real CLI Erase."""
import os
import re
import subprocess
import sys

binding = __import__('disk-utility-identity')
writer = __import__('boot-writer')
controls = __import__('test-boot-writer')


def run(receipt_path):
    personalities = {'apfs': 'APFS', 'ext4': 'ext4', 'ntfs': 'NTFS-linuxfs', 'f2fs': 'F2FS', 'btrfs': 'btrfs'}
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
        if binding.identity(transport=='volume')!=before:
            sys.exit('changed source or identity')
        if transport == 'volume' and personality == 'APFS':
            adapter='/System/Library/Filesystems/macfuse_apfs.fs/Contents/Resources/newfs_linuxfs_apfs'
            proc=subprocess.Popen([adapter,'-v','SPIKETEST','/dev/r'+name+'s1'],
                                  stdin=open('/dev/null'),stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT,close_fds=True)
            output=proc.communicate()[0]
            print(output)
            if proc.returncode!=1 or 'APFS requires an all-zero partition. Formatter declined to write.' not in output:
                sys.exit('expected a nonblank refusal')
            if binding.identity(True)!=before:
                sys.exit('changed scratch after APFS refusal')
            print('intact APFS fixture after nonblank refusal')
            return 0
        if transport == 'volume':
            return subprocess.call(['/usr/sbin/diskutil','eraseVolume',personality,'SPIKETEST','/dev/'+name+'s1'],
                                   stdin=open('/dev/null'),close_fds=True)
        if transport != 'cli':
            sys.exit('unexpected CLI transport')
        return subprocess.call(['/usr/sbin/diskutil', 'eraseDisk', personality, 'SPIKETEST', 'GPT', '/dev/' + name],
                               stdin=open('/dev/null'), close_fds=True)

    return checked_writer(expected, erase)


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('usage: disk-utility-cli-f2fs.py SCRATCH-RECEIPT')
    sys.exit(run(sys.argv[1]))
