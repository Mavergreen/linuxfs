#!/usr/bin/env python3
# platform: host-agnostic -- called by the Linux-only mounted-image driver
"""Bounded read-only lklfuse mounts of images mutated at actual probe reads.

usage: hostile-mount.py LKLFUSE PROBE SEEDDIR SCRATCH
Significant reds are kept in SCRATCH/failures and HOSTILE_KEEP when set.
"""
import hashlib
import os
import pathlib
import re
import runpy
import shutil
import signal
import subprocess
import sys
import time
import traceback

HERE = pathlib.Path(__file__).resolve().parent
PROBE = runpy.run_path(str(HERE / 'hostile-probe.py'))
SANITIZER = (b'AddressSanitizer', b'UndefinedBehaviorSanitizer', b'LeakSanitizer',
             b'runtime error:', b'DeadlySignal', b'SUMMARY:')
FILESYSTEMS = (('ext4', 'ext4'), ('btrfs', 'btrfs'), ('xfs', 'xfs'),
               ('ntfs', 'ntfs3'), ('f2fs', 'f2fs'), ('exfat', 'exfat'),
               ('vfat', 'vfat'), ('apfs', 'apfs'))


def digest(path):
    h = hashlib.sha256()
    with open(path, 'rb') as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def mounted(path):
    needle = (' ' + str(path) + ' ').encode()
    return needle in pathlib.Path('/proc/mounts').read_bytes()


def classify(code, mounted, listed, timed_out, clean, output, read_ok=False, disconnected=False):
    if not clean:
        return 'image changed or FUSE mount remained'
    if timed_out:
        return 'mount, listing, or unmount timed out'
    if any(mark in output for mark in SANITIZER):
        return 'sanitizer report'
    if code is None:
        return 'daemon did not exit'
    if code < 0:
        return 'daemon died by signal %d' % -code
    if (code == 1 and b"can't mount disk: Invalid argument\n" in output and
            (not mounted or (disconnected and not read_ok))):
        return None
    if mounted:
        if not listed:
            return 'mounted image gave neither a listing nor a named error'
        if code != 0:
            return 'mounted daemon exited %d' % code
    else:
        return 'image neither mounted nor gave the measured parser refusal'
    return None


def listing_named(status, output, mountpoint):
    if status == 0:
        return True
    if status not in (1, 2):
        return False
    path = re.escape(os.fsencode(mountpoint))
    named = re.compile(rb"^ls: (?:cannot access|cannot open directory|reading directory) '" +
                       path + rb"(?:/[^']*)?': .+$")
    lines = output.splitlines()
    return bool(lines) and all(named.match(line) for line in lines)


def disconnected_listing(status, output, mountpoint):
    expected = (b"ls: cannot access '" + os.fsencode(mountpoint) +
                b"': Transport endpoint is not connected\n")
    return status in (1, 2) and output == expected


def mountpoint_for(scratch, name):
    return pathlib.Path('/tmp') / ('hostile-mnt-' + scratch.name + '-' + name)


def select_offsets(fs, selected):
    if len(selected) < 3:
        return []
    return selected[:2] + selected[-2:] if len(selected) >= 4 else selected


def run_mount(binary, image, fs, scratch, name, require_mount=False):
    mountpoint = mountpoint_for(scratch, name)
    mountpoint.mkdir(mode=0o755)
    mountpoint.chmod(0o755)  # fusermount3 under Ubuntu AppArmor needs this.
    logfile = scratch / (name + '.mount.log')
    started = digest(image)
    seen = listed = timed_out = read_ok = disconnected = False
    code = None
    with open(logfile, 'wb', buffering=0) as log:
        process = subprocess.Popen([str(binary), '-f', '-o', 'type=%s,ro' % fs,
                                    str(image), str(mountpoint)],
                                   stdout=log, stderr=subprocess.STDOUT,
                                   start_new_session=True)
        try:
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                if mounted(mountpoint):
                    seen = True
                    break
                if process.poll() is not None:
                    break
                time.sleep(0.1)
            else:
                timed_out = True
            if seen:
                try:
                    read = subprocess.run(['ls', '-la', str(mountpoint)],
                                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                          timeout=5, env=dict(os.environ, LC_ALL='C'))
                    log.write(read.stdout)
                    read_ok = read.returncode == 0
                    listed = listing_named(read.returncode, read.stdout, mountpoint)
                    disconnected = disconnected_listing(read.returncode, read.stdout, mountpoint)
                except subprocess.TimeoutExpired as e:
                    timed_out = True
                    log.write((e.stdout or b'') + b'\nlisting timed out\n')
        finally:
            if seen and not mounted(mountpoint):
                listed = False
            if mounted(mountpoint):
                try:
                    unmount = subprocess.run(['fusermount3', '-uz', str(mountpoint)],
                                             stdout=log, stderr=subprocess.STDOUT, timeout=5)
                    if unmount.returncode:
                        log.write(b'\nunmount returned nonzero\n')
                except subprocess.TimeoutExpired:
                    timed_out = True
            try:
                code = process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                timed_out = True
                try:
                    os.killpg(process.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                try:
                    code = process.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    try:
                        os.killpg(process.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    try:
                        code = process.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        code = None
    left = mounted(mountpoint)
    if not left:
        mountpoint.rmdir()
    output = logfile.read_bytes()
    reason = classify(code, seen, listed, timed_out, digest(image) == started and not left,
                      output, read_ok=read_ok, disconnected=disconnected)
    if require_mount and not seen and reason is None:
        reason = 'valid seed was refused before mounting'
    return reason, logfile


def safe_mount(binary, image, fs, scratch, name, require_mount=False):
    """An unexpected harness error is a retained red, never a missing TAP row."""
    try:
        return run_mount(binary, image, fs, scratch, name, require_mount)
    except Exception:
        logfile = scratch / (name + '.mount.log')
        with open(logfile, 'ab') as log:
            log.write(('\nhostile mount harness exception:\n' + traceback.format_exc()).encode())
        mountpoint = mountpoint_for(scratch, name)
        if mounted(mountpoint):
            try:
                subprocess.run(['fusermount3', '-uz', str(mountpoint)], timeout=5,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            except (OSError, subprocess.TimeoutExpired):
                pass
        if not mounted(mountpoint):
            try:
                mountpoint.rmdir()
            except OSError:
                pass
        return 'mount harness exception (see retained log)', logfile


def preserve(name, image, trace, binary, probe, logfile, scratch, offset):
    folder = scratch / 'failures' / name
    folder.mkdir(parents=True, exist_ok=True)
    for src in (image, trace, binary, probe, logfile):
        if src.exists():
            shutil.copy2(src, folder / ({str(binary): 'lklfuse', str(probe): 'probe'}.get(str(src), src.name)))
    (folder / 'offset.txt').write_text(str(offset) + '\n')
    replay = folder / 'replay.sh'
    source_fs = name.split('-', 1)[0]
    fs = dict(FILESYSTEMS)[source_fs]
    replay.write_text('#!/bin/sh\nset -eu\nD=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)\n'
                      'PROBE_TRACE="$D/replayed.trace" timeout 5 "$D/probe" "$D/%s" || :\n'
                      'M=$(mktemp -d /tmp/hostile-replay.XXXXXX)\n'
                      'chmod 755 "$M"\n'
                      "trap 'fusermount3 -uz \"$M\" 2>/dev/null || :; rmdir \"$M\" 2>/dev/null || :' EXIT\n"
                      'timeout 15 "$D/lklfuse" -f -o type=%s,ro "$D/%s" "$M" &\n'
                      'p=$!; sleep 2; timeout 5 ls -la "$M" || :\n'
                      'fusermount3 -uz "$M" 2>/dev/null || :\nwait "$p"\n' % (image.name, fs, image.name))
    replay.chmod(0o700)
    external = os.environ.get('HOSTILE_KEEP')
    if external:
        target = pathlib.Path(external) / name
        target.mkdir(parents=True, exist_ok=True)
        for src in folder.iterdir():
            shutil.copy2(src, target / src.name)
        folder = target
    print('# REPLAY: sh %s' % (folder / 'replay.sh'), flush=True)


def main(argv):
    if len(argv) != 5:
        print(__doc__, file=sys.stderr)
        return 2
    binary, probe, seeds, scratch = map(pathlib.Path, argv[1:])
    if not binary.is_file() or not probe.is_file():
        print('not ok - lklfuse or sanitized probe binary missing')
        return 1
    count = failed = 0

    def check(good, label):
        nonlocal count, failed
        count += 1
        print('%s %d - %s' % ('ok' if good else 'not ok', count, label), flush=True)
        failed += not good

    for fs, opt in FILESYSTEMS:
        source = seeds / (fs + '.img')
        original = digest(source)
        trace = scratch / (fs + '.base.trace')
        reason, output, code = PROBE['probe'](probe, source, trace)
        try:
            reads = PROBE['ranges'](trace, source.stat().st_size)
            selected = PROBE['samples'](reads)
            offsets = select_offsets(fs, selected)
        except (OSError, ValueError) as e:
            offsets = []
            reason = reason or str(e)
        traced = all(any(first <= offset < end for first, end in reads) for offset in offsets) if offsets else False
        baseline = (reason is None and code == 0 and digest(source) == original and
                    len(offsets) >= 3 and traced and
                    (fs not in ('ntfs', 'exfat', 'apfs') or any(offset >= PROBE['SPAN'] for offset in offsets)))
        if not baseline:
            logfile = scratch / (fs + '.probe.log')
            logfile.write_bytes(output + ('\nreason: %s\n' % (reason or 'missing traced mutation bytes')).encode())
            preserve(fs + '-probe-baseline', source, trace, binary, probe, logfile, scratch, 'baseline')
        check(baseline, '%s: probe supplied traced mutation bytes' % fs)
        if not baseline:
            continue
        original_mode = source.stat().st_mode & 0o777
        source.chmod(0o444)
        try:
            reason, logfile = safe_mount(binary, source, opt, scratch, fs + '-baseline', require_mount=True)
        finally:
            source.chmod(original_mode)
        if reason:
            preserve(fs + '-baseline', source, trace, binary, probe, logfile, scratch, 'baseline')
        check(reason is None and digest(source) == original,
              '%s: valid seed mounts read-only and lists within the limit%s' % (fs, ': ' + reason if reason else ''))
        if reason:
            continue
        for index, offset in enumerate(offsets):
            name = '%s-%d' % (fs, offset)
            image = scratch / (name + '.img')
            subprocess.run(['cp', '--sparse=always', str(source), str(image)], check=True)
            image.chmod(0o644)
            with open(image, 'r+b', buffering=0) as stream:
                stream.seek(offset)
                old = stream.read(1)
                stream.seek(offset)
                stream.write(bytes([old[0] ^ (1 << (index % 8))]))
            image.chmod(0o444)
            before = digest(image)
            reason, logfile = safe_mount(binary, image, opt, scratch, name)
            good = reason is None and digest(image) == before and digest(source) == original
            if not good:
                preserve(name, image, trace, binary, probe, logfile, scratch, offset)
            check(good, '%s: read-byte mutation %d has no crash, hang or write%s' %
                  (fs, offset, ': ' + reason if reason else ''))
            image.unlink()
    print('1..%d' % count)
    return bool(failed)


if __name__ == '__main__':
    sys.exit(main(sys.argv))
