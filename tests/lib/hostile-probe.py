#!/usr/bin/env python3
# platform: host-agnostic
"""E4 first slice: replay kept probe corpus and mutate bytes a traced probe read.

usage: hostile-probe.py PROBE SEEDDIR SCRATCH [CORPUS]
Each significant failure keeps its image, trace, and output in SCRATCH/failures
and, when HOSTILE_KEEP is set, copies them there too. This is a bounded
eight-root-parser probe slice, not a full hostile-image corpus.
"""
import hashlib
import contextlib
import io
import os
import pathlib
import shlex
import shutil
import subprocess
import sys

SPAN = 0x11000
LIMIT = 10
TIMEOUT = 5
UNPACK_TIMEOUT = 30
SANITIZER = (b'AddressSanitizer', b'UndefinedBehaviorSanitizer', b'runtime error:',
             b'LeakSanitizer', b'DeadlySignal', b'SUMMARY:')
ROOT_PARSERS = ('ext4', 'btrfs', 'xfs', 'ntfs', 'f2fs', 'exfat', 'vfat', 'apfs')


def digest(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            h.update(block)
    return h.hexdigest()


def ranges(path, size):
    result = []
    with open(path, encoding='ascii') as f:
        for line in f:
            fields = line.split()
            if len(fields) != 2:
                raise ValueError('bad read trace: ' + repr(line))
            start, length = map(int, fields)
            if start < 0 or length <= 0 or start + length > size:
                raise ValueError('read trace outside image: ' + repr(line))
            result.append((start, start + length))
    if not result:
        raise ValueError('probe made no traced reads')
    return result


def samples(reads):
    """Choose early and later read ranges, including boundaries, without guessing offsets."""
    early, late = set(), set()
    for first, end in reads:
        for offset in (first, first + (end - first) // 2, end - 1):
            (late if offset >= SPAN else early).add(offset)
    return sorted(early)[:4] + sorted(late)[:LIMIT - 4]


def reported_type(fs, output):
    first, separator, _ = output.partition(b'\t')
    expected = b'ntfs3' if fs == 'ntfs' else fs.encode('ascii')
    return bool(separator) and first == expected


def baseline_good(fs, reason, status, output, unchanged, observed, offsets):
    traced = all(any(first <= offset < end for first, end in observed)
                 for offset in offsets)
    beyond = any(first >= SPAN for first, _ in observed)
    return (reason is None and status == 0 and reported_type(fs, output) and
            unchanged and len(offsets) >= 3 and traced and
            (fs not in ('ntfs', 'exfat', 'apfs') or beyond))


def mutant_good(fs, reason, status, output, unchanged):
    return (reason is None and unchanged and
            (status != 0 or reported_type(fs, output)))


def probe(binary, image, trace, timeout=TIMEOUT):
    # A prior invocation must never validate this one's refusal.
    try:
        trace.unlink()
    except FileNotFoundError:
        pass
    env = dict(os.environ, PROBE_TRACE=str(trace), ASAN_OPTIONS='detect_leaks=1:halt_on_error=1',
               UBSAN_OPTIONS='halt_on_error=1:print_stacktrace=1')
    try:
        result = subprocess.run([str(binary), str(image)], stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, env=env, timeout=timeout)
        output = result.stdout
        reason = None
        if result.returncode < 0:
            reason = 'signal %d' % -result.returncode
        elif result.returncode == 2:
            prefix = b'linuxfs-probe: ' + os.fsencode(str(image)) + b': '
            refusal = (output.startswith(prefix) and output.endswith(b'\n') and
                       b'\n' not in output[:-1] and len(output) > len(prefix) + 1)
            try:
                traced = bool(ranges(trace, image.stat().st_size))
            except (OSError, ValueError):
                traced = False
            if not (refusal and traced):
                reason = 'exit 2 without an opened image and a named read-error refusal'
        elif result.returncode not in (0, 1):
            reason = 'exit %d' % result.returncode
        if any(mark in output for mark in SANITIZER):
            reason = 'sanitizer report'
    except subprocess.TimeoutExpired as e:
        output = (e.stdout or b'') + b'\nTIMEOUT\n'
        reason = 'more than %s seconds' % timeout
        return reason, output, None
    return reason, output, result.returncode


def preserve(name, image, trace, output, scratch, binary):
    folder = scratch / 'failures' / name
    folder.mkdir(parents=True, exist_ok=True)
    for src in (image, trace):
        if src.exists():
            shutil.copyfile(src, folder / src.name)
    shutil.copy2(binary, folder / 'probe')
    (folder / 'probe.log').write_bytes(output)
    replay = folder / 'replay.sh'
    replay.write_text('#!/bin/sh\nset -eu\nD=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)\n'
                      'PROBE_TRACE="$D/replayed.trace" ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 '
                      'UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 '
                      '"$D/probe" "$D"/%s\n' % shlex.quote(image.name))
    replay.chmod(0o700)
    external = os.environ.get('HOSTILE_KEEP')
    if external:
        target = pathlib.Path(external) / name
        target.mkdir(parents=True, exist_ok=True)
        for src in folder.iterdir():
            shutil.copy2(src, target / src.name)
        folder = target
    print('# REPLAY: sh %s' % (folder / 'replay.sh'))


def run(binary, seeds, scratch, corpus):
    count = failed = 0

    def check(good, label):
        nonlocal count, failed
        count += 1
        print('%s %d - %s' % ('ok' if good else 'not ok', count, label), flush=True)
        failed += not good

    # Negative fixtures make the failure classifier and traced-range rule visible.
    check(samples([(0, SPAN), (SPAN + 7, SPAN + 11)])[-1] == SPAN + 10,
          'mutations include a read beyond the initial 68 KiB')
    check(all(any(a <= x < b for a, b in [(0, SPAN), (SPAN + 7, SPAN + 11)])
              for x in samples([(0, SPAN), (SPAN + 7, SPAN + 11)])),
          'every selected mutation byte was returned by a traced read')
    check(not baseline_good('xfs', None, 0, b'ext4\t\n', True,
                            [(0, SPAN)], [0, SPAN // 2, SPAN - 1]),
          'a fresh XFS image reported as ext4 cannot pass baseline')
    check(not mutant_good('xfs', None, 0, b'ext4\t\n', True),
          'a traced XFS mutation reported as ext4 cannot pass')
    fixture = scratch / 'classifier-fixture.sh'
    dummy = scratch / 'classifier-image'
    dummy.write_bytes(b'untouched')
    named = 'linuxfs-probe: %s: Input/output error' % dummy
    cases = [('unknown', '#!/bin/sh\necho unknown\nexit 1\n', True),
             ('traced read error', '#!/bin/sh\necho "0 8" > "$PROBE_TRACE"\necho "%s"\nexit 2\n' % named, True),
             ('untraced read error', '#!/bin/sh\necho "%s"\nexit 2\n' % named, False),
             ('silent exit 2', '#!/bin/sh\necho "0 8" > "$PROBE_TRACE"\nexit 2\n', False),
             ('signal', '#!/bin/sh\nkill -TERM $$\n', False),
             ('sanitizer', '#!/bin/sh\necho AddressSanitizer: fixture\nexit 0\n', False),
             ('timeout', '#!/bin/sh\nexec sleep 3\n', False)]
    for label, script, allowed in cases:
        fixture.write_text(script)
        fixture.chmod(0o700)
        reason, _, _ = probe(fixture, dummy, scratch / 'classifier.trace', timeout=0.1)
        check((reason is None) == allowed, 'classifier %s is %s' % (label, 'accepted' if allowed else 'refused'))
    absent = scratch / 'absent-image'
    fixture.write_text('#!/bin/sh\necho "0 8" > "$PROBE_TRACE"\necho "linuxfs-probe: %s: Input/output error"\nexit 2\n' % absent)
    fixture.chmod(0o700)
    reason, _, _ = probe(fixture, absent, scratch / 'classifier.trace', timeout=0.1)
    check(reason is not None, 'classifier missing image is refused despite a fake read trace')
    fixture_trace = scratch / 'classifier.trace'
    fixture_trace.write_text('0 8\n')
    saved_keep = os.environ.get('HOSTILE_KEEP')
    local_keep = scratch / 'classifier-external'
    os.environ['HOSTILE_KEEP'] = str(local_keep)
    try:
        with contextlib.redirect_stdout(io.StringIO()):
            preserve('fixture', dummy, fixture_trace, b'sanitizer fixture', scratch, fixture)
    finally:
        if saved_keep is None:
            del os.environ['HOSTILE_KEEP']
        else:
            os.environ['HOSTILE_KEEP'] = saved_keep
    check(all((local_keep / 'fixture' / name).is_file()
              for name in ('classifier-image', 'classifier.trace', 'probe.log', 'probe', 'replay.sh')),
          'a red probe retains a replayable image, trace, output and binary outside container scratch')

    for kept in sorted(corpus.glob('*.img.gz')):
        image = scratch / ('corpus-' + kept.name[:-3])
        with open(image, 'wb') as out:
            uncompress = subprocess.run(['gzip', '-dc', str(kept)], stdout=out, timeout=UNPACK_TIMEOUT)
        if uncompress.returncode:
            check(False, '%s: kept corpus decompresses' % kept.name)
            continue
        before = digest(image)
        trace = scratch / (kept.name + '.trace')
        reason, output, _ = probe(binary, image, trace)
        good = reason is None and digest(image) == before
        if not good:
            preserve('corpus-' + kept.stem, image, trace, output, scratch, binary)
        check(good, '%s: kept hostile probe image has no crash, sanitizer or write' % kept.name)
        image.unlink()
        if trace.exists():
            trace.unlink()

    for fs in ROOT_PARSERS:
        source = seeds / (fs + '.img')
        original = digest(source)
        trace = scratch / (fs + '.base.trace')
        reason, output, status = probe(binary, source, trace)
        try:
            observed = ranges(trace, source.stat().st_size)
            offsets = samples(observed)
        except (OSError, ValueError) as e:
            observed, offsets = [], []
            reason = reason or str(e)
        good = baseline_good(fs, reason, status, output, digest(source) == original,
                             observed, offsets)
        if not good:
            preserve(fs + '-baseline', source, trace, output, scratch, binary)
        check(good, '%s: sanitizer probe traced mutation bytes without changing its seed' % fs)
        if not good:
            continue
        print('# seed %s sha256=%s reported=%s traced-offsets=%s' %
              (fs, original, output.partition(b'\t')[0].decode('ascii', 'replace'), offsets))
        observed_exit = {}
        for index, offset in enumerate(offsets):
            image = scratch / ('%s-%d.img' % (fs, offset))
            mutant_trace = scratch / ('%s-%d.trace' % (fs, offset))
            subprocess.run(['cp', '--sparse=always', str(source), str(image)], check=True)
            with open(image, 'r+b', buffering=0) as f:
                f.seek(offset)
                old = f.read(1)
                f.seek(offset)
                f.write(bytes([old[0] ^ (1 << (index % 8))]))
            changed = digest(image)
            reason, output, status = probe(binary, image, mutant_trace)
            observed_exit[status] = observed_exit.get(status, 0) + 1
            good = mutant_good(fs, reason, status, output,
                               digest(image) == changed and digest(source) == original)
            if not good:
                preserve('%s-%d' % (fs, offset), image, mutant_trace, output, scratch, binary)
            check(good, '%s: traced byte %d has no crash, sanitizer or image write' % (fs, offset))
            image.unlink()
            if mutant_trace.exists():
                mutant_trace.unlink()
        print('# %s mutated probe exits: %s' % (fs, sorted(observed_exit.items())))
    print('1..%d' % count)
    return bool(failed)


def main(argv):
    if len(argv) not in (4, 5):
        print(__doc__, file=sys.stderr)
        return 2
    binary, seeds, scratch = pathlib.Path(argv[1]), pathlib.Path(argv[2]), pathlib.Path(argv[3])
    corpus = pathlib.Path(argv[4]) if len(argv) == 5 else pathlib.Path('/nonexistent')
    try:
        return run(binary, seeds, scratch, corpus)
    except (OSError, ValueError, subprocess.SubprocessError) as e:
        print('not ok - hostile probe harness: %s' % e)
        external = os.environ.get('HOSTILE_KEEP')
        if external:
            target = pathlib.Path(external) / 'harness-exception'
            shutil.copytree(scratch, target, dirs_exist_ok=True)
            print('# REPLAY: hostile-probe %s' % target)
        print('# scratch kept: %s' % scratch)
        return 1


if __name__ == '__main__':
    sys.exit(main(sys.argv))
