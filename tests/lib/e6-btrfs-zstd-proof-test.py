#!/usr/bin/env python3
"""Focused tree-proof controls for the bounded E6 Btrfs zstd fixture."""
import importlib.util
from pathlib import Path
import tempfile

source = Path(__file__).with_name('e6-btrfs-zstd.py')
spec = importlib.util.spec_from_file_location('e6_btrfs_zstd', source)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def tree(target_compression='3 (zstd)', extra=False, missing_name=False):
    name = 'other.bin' if missing_name else 'compressible.bin'
    rows = '''item 1 key (256 DIR_ITEM 1)
        location key (257 INODE_ITEM 0) type FILE
        name: %s
item 2 key (256 DIR_INDEX 2)
        location key (257 INODE_ITEM 0) type FILE
        name: %s
item 3 key (257 EXTENT_DATA 0)
        generation 9 type 1 (regular)
        extent data disk byte 13631488 nr 4096
        extent data offset 0 nr 131072 ram 131072
        extent compression %s
''' % (name, name, target_compression)
    if extra:
        rows += '''item 4 key (258 EXTENT_DATA 0)
        generation 9 type 1 (regular)
        extent data disk byte 13635584 nr 4096
        extent data offset 0 nr 131072 ram 131072
        extent compression 3 (zstd)
'''
    return rows


tests = [
    ('target inode has compressed zstd extent', tree(), True),
    ('target inode is zlib despite another zstd inode', tree('1 (zlib)', extra=True), False),
    ('target inode has uncompressed extent', tree('0 (none)'), False),
    ('zstd extent belongs to another name', tree(missing_name=True), False),
    ('no target extent', tree().split('item 3 key')[0], False),
    ('target extent is not smaller than logical bytes', tree().replace('nr 4096', 'nr 131072'), False),
    ('contradictory zstd and zlib lines on one extent',
     tree().replace('extent compression 3 (zstd)',
                    'extent compression 3 (zstd)\n        extent compression 1 (zlib)'), False),
    ('contradictory physical lengths on one extent',
     tree().replace('extent data disk byte 13631488 nr 4096',
                    'extent data disk byte 13631488 nr 4096\n'
                    '        extent data disk byte 13631488 nr 131072'), False),
    ('contradictory logical lengths on one extent',
     tree().replace('extent data offset 0 nr 131072 ram 131072',
                    'extent data offset 0 nr 131072 ram 131072\n'
                    '        extent data offset 0 nr 65536 ram 65536'), False),
]
for n, (label, data, expected) in enumerate(tests, 1):
    try:
        module.require_zstd_extent(data, 'compressible.bin', 131072)
        passed = True
    except ValueError:
        passed = False
    if passed != expected:
        raise SystemExit('not ok %d - %s' % (n, label))
    print('ok %d - %s' % (n, label))
with tempfile.TemporaryDirectory(prefix='e6-btrfs-checker-') as directory:
    first_checker = len(tests) + 1
    log = Path(directory) / 'checker.log'
    log.write_text('found 319488 bytes used, no error found\n')
    module.require_clean_checker(log)
    print('ok %d - one clean Btrfs checker summary passes' % first_checker)
    log.write_text('found 319488 bytes used, no error found\nFix? no\n')
    try:
        module.require_clean_checker(log)
    except RuntimeError:
        print('ok %d - rc0 with an unresolved repair prompt is refused' % (first_checker + 1))
    else:
        raise SystemExit('not ok %d - unresolved repair prompt passed' % (first_checker + 1))
    for n, (label, diagnostic) in enumerate((
            ('plural errors', '3 errors found'),
            ('plural warnings', '2 warnings'),
            ('corruption', 'corruption detected')), first_checker + 2):
        log.write_text('found 319488 bytes used, no error found\n' + diagnostic + '\n')
        try:
            module.require_clean_checker(log)
        except RuntimeError:
            print('ok %d - rc0 checker %s is refused' % (n, label))
        else:
            raise SystemExit('not ok %d - rc0 checker %s passed' % (n, label))
print('1..%d' % (first_checker + 4))
