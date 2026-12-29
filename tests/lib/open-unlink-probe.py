#!/usr/bin/env python3
# platform: Linux -- bounded direct model repro on a mounted ext4 directory
"""Exercise POSIX open-file behavior after unlink and rename-over-open.

usage: open-unlink-probe.py MOUNT RESULT.json
The result is written outside MOUNT, including failures; exit 0 only when all
directory names and open-descriptor operations have their native semantics.
"""
import errno
import json
import os
import pathlib
import sys


def main(root, out):
    root = pathlib.Path(root)
    events = []
    failed = False

    def check(name, operation, wanted):
        nonlocal failed
        try:
            got = operation()
            good = got == wanted
            events.append({'step': name, 'got': got, 'want': wanted, 'ok': good})
        except OSError as error:
            good = False
            events.append({'step': name, 'errno': errno.errorcode.get(error.errno, error.errno),
                           'want': wanted, 'ok': False})
        failed |= not good

    d = root / 'd'
    d.mkdir()
    first = d / 'open'
    fd = os.open(first, os.O_CREAT | os.O_EXCL | os.O_RDWR, 0o644)
    try:
        os.write(fd, b'A' * 512)
        os.fsync(fd)
        check('unlink open file', lambda: os.unlink(first), None)
        check('list after unlink', lambda: sorted(os.listdir(d)), [])
        check('rmdir while file open', lambda: os.rmdir(d), None)
        check('fstat after unlink', lambda: os.fstat(fd).st_size, 512)
        check('pread after unlink', lambda: os.pread(fd, 512, 0).hex(), (b'A' * 512).hex())
        check('ftruncate after unlink', lambda: os.ftruncate(fd, 128), None)
        check('pwrite after unlink', lambda: os.pwrite(fd, b'B' * 16, 16), 16)
        check('fsync after unlink', lambda: os.fsync(fd), None)
        check('pread modified unlinked file', lambda: os.pread(fd, 128, 0).hex(),
              (b'A' * 16 + b'B' * 16 + b'A' * 96).hex())
    finally:
        check('close unlinked file', lambda: os.close(fd), None)
    check('hidden name gone after close', lambda: sorted(os.listdir(d)) if d.exists() else [], [])
    if d.exists():
        check('rmdir after close', lambda: os.rmdir(d), None)

    r = root / 'r'
    r.mkdir()
    old, new = r / 'old', r / 'new'
    old.write_bytes(b'O' * 256)
    new.write_bytes(b'N' * 256)
    fd = os.open(old, os.O_RDWR)
    try:
        check('rename over open file', lambda: os.replace(new, old), None)
        check('list after replace', lambda: sorted(os.listdir(r)), ['old'])
        check('fstat overwritten file', lambda: os.fstat(fd).st_size, 256)
        check('pread overwritten file', lambda: os.pread(fd, 256, 0).hex(), (b'O' * 256).hex())
        check('ftruncate overwritten file', lambda: os.ftruncate(fd, 128), None)
        check('fsync overwritten file', lambda: os.fsync(fd), None)
    finally:
        check('close overwritten file', lambda: os.close(fd), None)
    check('replacement content survives close', lambda: old.read_bytes().hex(), (b'N' * 256).hex())
    check('hidden name gone after replacement close', lambda: sorted(os.listdir(r)), ['old'])
    fd = os.open(r, os.O_RDONLY | getattr(os, 'O_DIRECTORY', 0))
    try:
        check('fsync replacement directory', lambda: os.fsync(fd), None)
    finally:
        os.close(fd)
    pathlib.Path(out).write_text(json.dumps({'events': events, 'passed': not failed}, indent=2) + '\n')
    for event in events:
        print('%s: %s' % ('ok' if event['ok'] else 'not ok', event['step']))
        if not event['ok']:
            print('  got=%s errno=%s want=%s' % (str(event.get('got'))[:120], event.get('errno'),
                                                str(event['want'])[:120]))
    return int(failed)


if __name__ == '__main__':
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    sys.exit(main(sys.argv[1], sys.argv[2]))
