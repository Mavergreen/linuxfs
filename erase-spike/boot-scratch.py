#!/usr/bin/env python3
"""Patch the pinned VM action locally for a boot-attached, no-Erase diagnostic."""
import os
from pathlib import Path
import re
import sys

boot, scratch = map(Path, sys.argv[1:])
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
    image.seek(4096)
    image.write(('linuxfs-scratch:' + nonce).encode('ascii'))
boot.write_text(text.replace(anchor, anchor +
    '  -drive "id=linuxfsscratch,if=none,format=raw,file=%s" \\\n' % scratch +
    '  -device ide-hd,bus=ide.1,unit=0,drive=linuxfsscratch,serial=linuxfs-scratch \\\n'
    '  -monitor none \\\n'))