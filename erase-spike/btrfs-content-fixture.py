#!/usr/bin/env python3
"""Build a fresh fixed fixture; attach via read-only USB BOT (not AHCI qualification)."""
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys

SIZE = 256 * 1024 * 1024
SECTOR = 512
RANGES = [(2048, 131072), (133120, 131072)]
ANCHOR = '  -device ide-hd,bus=ide.0,drive=target ' + '\\' + '\n'


def make_fixture(fd, nonce, large=False):
    capacity = 384 * 1024 * 1024 if large else SIZE
    ranges = [(2048, 524288), (526336, 131072)] if large else RANGES
    layout = 'label: gpt\n' + ''.join('start=%d, size=%d, type=linux\n' % r for r in ranges)
    # sfdisk opens an inherited procfd, never the runner's original path.
    fdpath = '/proc/self/fd/%d' % fd
    os.ftruncate(fd, capacity)
    subprocess.run(['sfdisk', '--no-reread', '--no-tell-kernel', fdpath],
                   input=layout.encode('ascii'),
                   pass_fds=(fd,), check=True)
    table = json.loads(subprocess.check_output(['sfdisk', '--json', fdpath], pass_fds=(fd,)))['partitiontable']
    if (table['label'] != 'gpt' or table['sectorsize'] != SECTOR or
            [(p['start'], p['size']) for p in table['partitions']] != ranges):
        raise RuntimeError('unexpected GPT fixture layout')
    start, size = ranges[1]
    offset = (start + size - 1) * SECTOR
    for at, marker in ((32768, b'linuxfs-scratch:' + nonce),
                       (offset, b'linuxfs-content-end:' + nonce)):
        if os.pread(fd, SECTOR, at) != bytes(SECTOR):
            raise RuntimeError('marker extent is not zero')
        if os.pwrite(fd, marker.ljust(SECTOR, b'\0'), at) != SECTOR:
            raise RuntimeError('short marker write')
    os.fsync(fd)
    for i, (start, size) in enumerate(ranges, 1):
        print('host ledger slice=%d base=%d length=%d marker-relative=%d' %
              (i, start * SECTOR, size * SECTOR, -1 if i == 1 else offset - start * SECTOR))
    digest = hashlib.sha256()
    for off in range(0, capacity, 1024 * 1024):
        chunk = os.pread(fd, 1024 * 1024, off)
        if len(chunk) != 1024 * 1024:
            raise RuntimeError('short hash read')
        digest.update(chunk)
    return digest.hexdigest()


def main():
    boot_arg, run = sys.argv[1:]
    nonce = os.environ['LINUXFS_ERASE_SPIKE_NONCE']
    if not re.fullmatch(r'[0-9]{1,14}-[0-9]{1,4}', run) or not re.fullmatch(r'[0-9a-f]{64}', nonce):
        sys.exit('invalid run credential')
    temp = Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
    path = temp / 'linuxfs-fixed-scratch.raw'
    baseline = temp / 'btrfs-content-sha256'
    boot = Path(boot_arg)
    text = boot.read_text()
    if text.count(ANCHOR) != 1 or not re.fullmatch(r'[-/._a-zA-Z0-9]+', str(path)):
        sys.exit('unexpected VM attachment anchor or fixture path')

    fd = os.open(str(path), os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1 or st.st_size != 0:
            sys.exit('not a newly created regular file')
        digest = make_fixture(fd, nonce.encode('ascii'))
        named = path.lstat()
        if (named.st_dev, named.st_ino, named.st_nlink, named.st_size) != (st.st_dev, st.st_ino, 1, SIZE):
            sys.exit('fixture pathname changed')
        os.fchmod(fd, 0o400)
        with baseline.open('x') as stream:
            stream.write('%s  %s\n' % (digest, path))
    finally:
        os.close(fd)

    # No writable fallback. QEMU must fail to boot rather than drop readonly=on.
    options = [
        '-drive "id=linuxfsscratch,if=none,format=raw,file=%s,readonly=on"' % path,
        '-device usb-bot,id=linuxfsro,bus=usb.0',
        '-device scsi-hd,bus=linuxfsro.0,drive=linuxfsscratch,vendor=LINUXFS,product=ScratchRO',
        '-monitor none',
    ]
    boot.write_text(text.replace(ANCHOR, ANCHOR + ''.join('  ' + opt + ' \\\n' for opt in options)))


if __name__ == '__main__':
    main()
