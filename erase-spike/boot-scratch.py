#!/usr/bin/env python3
"""Patch the pinned VM action locally to attach a fresh fixed scratch disk."""
import os
from pathlib import Path
import re
import sys

populated = len(sys.argv) == 5 and sys.argv[4] == '--previous-btrfs'
gap = populated or (len(sys.argv) == 5 and sys.argv[4] == '--gpt-gap')
if not gap and len(sys.argv) not in (3, 4):
    sys.exit('usage: boot-scratch.py BOOT_SCRIPT NEW_IMAGE [RUN-ATTEMPT [--gpt-gap|--previous-btrfs]]')
boot, scratch = map(Path, sys.argv[1:3])
model = ''
if len(sys.argv) >= 4:
    run = sys.argv[3]
    if not re.fullmatch(r'[0-9]{1,14}-[0-9]{1,4}', run):
        sys.exit('bad scratch model suffix')
    model = ',model="QEMU HARDDISK LFS%s"' % run
nonce = os.environ['LINUXFS_ERASE_SPIKE_NONCE']
if not re.fullmatch('[0-9a-f]{64}', nonce):
    sys.exit('bad scratch marker')
anchor = '  -device ide-hd,bus=ide.0,drive=target \\\n'
text = boot.read_text()
if text.count(anchor) != 1:
    sys.exit('expected exactly one pinned boot disk argument')
if not re.fullmatch(r'[-/._a-zA-Z0-9]+', str(scratch)) or not scratch.is_absolute():
    sys.exit('unexpected scratch path')
with scratch.open('xb') as image:
    image.truncate(256 * 1024 * 1024)
    # Sector 36 is outside both the 128-entry GPT and the slice starting at 40.
    image.seek(18432 if gap else 32768 if model else 4096)
    image.write(('linuxfs-scratch:' + nonce).encode('ascii'))
    if populated:
        image.seek(20480)
        remaining = 268394496
        while remaining:
            chunk = sys.stdin.buffer.read(min(remaining,1 << 20))
            if not chunk or image.write(chunk) != len(chunk):
                sys.exit('short Btrfs fixture')
            remaining -= len(chunk)
        if sys.stdin.buffer.read(1):
            sys.exit('oversized Btrfs fixture')
boot.write_text(text.replace(anchor, anchor +
    '  -drive "id=linuxfsscratch,if=none,format=raw,file=%s" \\\n' % scratch +
    '  -device ide-hd,bus=ide.1,unit=0,drive=linuxfsscratch,serial=linuxfs-scratch%s \\\n' % model +
    '  -monitor none \\\n'))