#!/usr/bin/env python3
# platform: host-agnostic -- classifier fixtures need no mounted image
"""Negative controls for E4 hibercheck classification."""
import importlib.util
import pathlib
import sys
import tempfile

sys.dont_write_bytecode = True
path = pathlib.Path(__file__).with_name('hostile-hiber.py')
spec = importlib.util.spec_from_file_location('hostile_hiber', path)
hiber = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hiber)
with tempfile.TemporaryDirectory(prefix='hostile-hiber-unit.') as temp:
    image = pathlib.Path(temp) / 'disk.img'
    trace = pathlib.Path(temp) / 'disk.trace'
    image.write_bytes(b'12345678')
    trace.write_text('0 8\n')
    before = hiber.digest(image)
    cases = [
        ('clean', 0, b'', True),
        ('hibernated', 10, b'Windows is hibernated (hiberfil.sys)\n', True),
        ('named refusal', 1, b"can't mount disk: Invalid argument\n", True),
        ('unnamed refusal', 1, b'kernel boot noise\n', False),
        ('trace failed', 125, b'', False),
        ('signal', -11, b'', False),
        ('timeout', None, b'', False),
        ('sanitizer', 0, b'AddressSanitizer: boom\n', False),
    ]
    bad = 0
    for number, (label, code, output, allowed) in enumerate(cases, 1):
        good = (hiber.classify(code, output, trace, image, before) is None) == allowed
        print('%s %d - %s' % ('ok' if good else 'not ok', number, label))
        bad += not good
    trace.unlink()
    good = hiber.classify(0, b'', trace, image, before) is not None
    print('%s 9 - missing trace is red' % ('ok' if good else 'not ok'))
    bad += not good
    trace.write_text('0 8\n')
    image.write_bytes(b'changed!')
    good = hiber.classify(0, b'', trace, image, before) is not None
    print('%s 10 - image write is red' % ('ok' if good else 'not ok'))
    bad += not good
    snapshot = pathlib.Path(temp) / 'before-original.img'
    snapshot.write_bytes(b'original!')
    binary = pathlib.Path(temp) / 'lklfuse'
    shim = pathlib.Path(temp) / 'trace.so'
    binary.write_bytes(b'binary')
    shim.write_bytes(b'shim')
    hiber.preserve('fixture', image, trace, binary, shim, b'fixture failure',
                   pathlib.Path(temp), 4, snapshot)
    kept = pathlib.Path(temp) / 'failures' / 'fixture'
    replay = (kept / 'replay.sh').read_text()
    good = ((kept / 'before.img').read_bytes() == b'original!' and
            (kept / 'after.img').read_bytes() == b'changed!' and
            'rm -f "$D/replayed.trace"' in replay and
            hiber.digest(snapshot) in (kept / 'digests.txt').read_text() and
            hiber.digest(image) in (kept / 'digests.txt').read_text())
    print('%s 11 - red replay keeps pre-run bytes, aftermath, digests and fresh trace' %
          ('ok' if good else 'not ok'))
    bad += not good
    print('1..11')
    raise SystemExit(bool(bad))
