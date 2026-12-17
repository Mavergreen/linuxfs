#!/usr/bin/env python3
"""Mutate only the runner-created duplicate GPT tables, never a device."""
import os
import stat
import struct
import sys
import zlib
from pathlib import Path

path = Path(sys.argv[1])
layout = sys.argv[2]
if layout not in ('overlap', 'metadata'):
    sys.exit('unsupported negative fixture layout')
if path.parent != Path(os.environ['RUNNER_TEMP']) or path.name != 'linuxfs-fixed-scratch.raw':
    sys.exit('not the runner scratch path')
fd = os.open(path, os.O_RDWR | os.O_NOFOLLOW)
with os.fdopen(fd, 'r+b') as image:
    st = os.fstat(image.fileno())
    if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1 or st.st_size != 256 * 1024 * 1024:
        sys.exit('not the freshly created scratch file')
    image.seek(32768)
    token = ('linuxfs-scratch:' + os.environ['LINUXFS_ERASE_SPIKE_NONCE']).encode('ascii')
    if image.read(len(token)) != token:
        sys.exit('missing run-specific fixture marker')
    plans = []
    for header_lba in (1, st.st_size // 512 - 1):
        image.seek(header_lba * 512)
        header = bytearray(image.read(512))
        if header[:8] != b'EFI PART' or struct.unpack_from('<I', header, 12)[0] != 92:
            sys.exit('unsupported GPT header')
        table_lba, entry_count, entry_size, entries_crc = struct.unpack_from('<QIII', header, 72)
        if entry_count != 128 or entry_size != 128 or not 0 < table_lba < st.st_size // 512 - 32:
            sys.exit('unsupported GPT entry table')
        image.seek(table_lba * 512)
        entries = bytearray(image.read(entry_count * entry_size))
        if zlib.crc32(entries) != entries_crc:
            sys.exit('invalid initial GPT entries CRC')
        if struct.unpack_from('<QQ', entries, 32) != (2048, 133119) or struct.unpack_from('<QQ', entries, 160) != (133120, 264191):
            sys.exit('unexpected scratch extents')
        if layout == 'overlap':
            struct.pack_into('<QQ', entries, 160, 133119, 264190)
        else:
            struct.pack_into('<QQ', entries, 160, 133120, st.st_size // 512 - 1)
        struct.pack_into('<I', header, 88, zlib.crc32(entries))
        struct.pack_into('<I', header, 16, 0)
        struct.pack_into('<I', header, 16, zlib.crc32(header[:92]))
        plans.append((header_lba, header, table_lba, entries))
    for header_lba, header, table_lba, entries in plans:
        image.seek(table_lba * 512)
        image.write(entries)
        image.seek(header_lba * 512)
        image.write(header)
    print('%s negative fixture built in scratch file' % layout)
