#!/usr/bin/env python3
# platform: host-agnostic -- called by the Linux-only hibercheck driver
"""Bounded E4 hibercheck mutations at bytes its whole parse actually read."""
import hashlib
import os
import pathlib
import runpy
import shutil
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
PROBE = runpy.run_path(str(HERE / 'hostile-probe.py'))
BAD = (b'AddressSanitizer', b'UndefinedBehaviorSanitizer', b'LeakSanitizer',
       b'runtime error:', b'DeadlySignal', b'SUMMARY:')


def digest(path):
    h = hashlib.sha256()
    with open(path, 'rb') as stream:
        for block in iter(lambda: stream.read(1 << 20), b''):
            h.update(block)
    return h.hexdigest()


def classify(code, output, trace, image, before):
    if digest(image) != before:
        return 'hibercheck wrote its image'
    if code is None:
        return 'hibercheck timed out'
    if code < 0 or code in (125, 126):
        return 'hibercheck crashed, tracing failed, or image write was attempted: %s' % code
    if any(mark in output for mark in BAD):
        return 'sanitizer report'
    try:
        PROBE['ranges'](trace, image.stat().st_size)
    except (OSError, ValueError) as error:
        return 'missing or invalid whole-parse trace: %s' % error
    if code in (0, 10):
        return None
    if code == 1 and b"can't mount disk: Invalid argument\n" in output:
        return None
    return 'unexpected status or unnamed refusal: %s' % code


def invoke(binary, shim, image, trace, before, timeout=15):
    if trace.exists():
        trace.unlink()
    env = dict(os.environ, LD_PRELOAD=str(shim), HIBER_TRACE_IMAGE=str(image), HIBER_TRACE=str(trace))
    try:
        result = subprocess.run([str(binary), '-o', 'type=ntfs3,hibercheck', str(image)],
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                env=env, timeout=timeout)
        output, code = result.stdout, result.returncode
    except subprocess.TimeoutExpired as error:
        output, code = (error.stdout or b'') + b'\nTIMEOUT\n', None
    return classify(code, output, trace, image, before), output, code


def preserve(name, image, trace, binary, shim, output, scratch, offset, snapshot):
    folder = scratch / 'failures' / name
    folder.mkdir(parents=True, exist_ok=True)
    for source, target in ((image, 'after.img'), (snapshot, 'before.img'), (trace, trace.name),
                           (binary, 'lklfuse'), (shim, 'trace.so')):
        if source.exists():
            shutil.copy2(source, folder / target)
    (folder / 'hiber.log').write_bytes(output)
    (folder / 'offset.txt').write_text(str(offset) + '\n')
    (folder / 'digests.txt').write_text('before %s\nafter  %s\n' %
                                        (digest(snapshot), digest(image)))
    replay = folder / 'replay.sh'
    replay.write_text('#!/bin/sh\nset -eu\nD=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)\n'
                      'cp "$D/before.img" "$D/replay.img"\nrm -f "$D/replayed.trace"\n'
                      'HIBER_TRACE_IMAGE="$D/replay.img" HIBER_TRACE="$D/replayed.trace" '
                      'LD_PRELOAD="$D/trace.so" timeout 15 "$D/lklfuse" '
                      '-o type=ntfs3,hibercheck "$D/replay.img"\n')
    replay.chmod(0o700)
    external = os.environ.get('HOSTILE_KEEP')
    if external:
        target = pathlib.Path(external) / ('hiber-' + name)
        target.mkdir(parents=True, exist_ok=True)
        for source in folder.iterdir():
            shutil.copy2(source, target / source.name)
        folder = target
    print('# REPLAY: sh %s' % (folder / 'replay.sh'), flush=True)


def main(argv):
    if len(argv) != 5:
        print('usage: hostile-hiber.py LKLFUSE SHIM SEEDDIR SCRATCH', file=sys.stderr)
        return 2
    binary, shim, seeds, scratch = map(pathlib.Path, argv[1:])
    count = failed = 0

    def check(good, label):
        nonlocal count, failed
        count += 1
        print('%s %d - %s' % ('ok' if good else 'not ok', count, label), flush=True)
        failed += not good

    for kind, expected in (('clean', 0), ('hiber', 10)):
        source = seeds / (kind + '.img')
        original = digest(source)
        baseline_snapshot = scratch / (kind + '.before.img')
        subprocess.run(['cp', '--sparse=always', str(source), str(baseline_snapshot)], check=True)
        trace = scratch / (kind + '.base.trace')
        reason, output, code = invoke(binary, shim, source, trace, original)
        try:
            reads = PROBE['ranges'](trace, source.stat().st_size)
            chosen = PROBE['samples'](reads)
            offsets = chosen[:2] + chosen[4:6]
        except (OSError, ValueError) as error:
            offsets = []
            reason = reason or str(error)
        good = (reason is None and code == expected and len(offsets) == 4 and
                any(offset >= PROBE['SPAN'] for offset in offsets))
        if not good:
            preserve(kind + '-baseline', source, trace, binary, shim, output, scratch, 'baseline', baseline_snapshot)
        baseline_snapshot.unlink()
        check(good, '%s: expected hibercheck answer and traced reads beyond 68 KiB' % kind)
        if not good:
            continue
        for index, offset in enumerate(offsets):
            image = scratch / ('%s-%d.img' % (kind, offset))
            subprocess.run(['cp', '--sparse=always', str(source), str(image)], check=True)
            image.chmod(0o644)
            with open(image, 'r+b', buffering=0) as stream:
                stream.seek(offset)
                old = stream.read(1)
                stream.seek(offset)
                stream.write(bytes([old[0] ^ (1 << (index % 8))]))
            image.chmod(0o444)
            before = digest(image)
            snapshot = scratch / (image.stem + '.before.img')
            subprocess.run(['cp', '--sparse=always', str(image), str(snapshot)], check=True)
            mutated_trace = scratch / (image.stem + '.trace')
            reason, output, code = invoke(binary, shim, image, mutated_trace, before)
            print('# %s: hibercheck exit %s%s' %
                  (image.stem, code, ', named parser refusal' if code == 1 and
                   b"can't mount disk: Invalid argument\n" in output else ''), flush=True)
            good = reason is None and digest(source) == original
            if not good:
                preserve(image.stem, image, mutated_trace, binary, shim, output, scratch, offset, snapshot)
            check(good, '%s: traced byte %d has no crash, sanitizer, timeout or write%s' %
                  (kind, offset, ': ' + reason if reason else ''))
            image.unlink()
            snapshot.unlink()
    print('1..%d' % count)
    return bool(failed)


if __name__ == '__main__':
    sys.exit(main(sys.argv))
