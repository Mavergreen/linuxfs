#!/usr/bin/env python3
# platform: Linux with a native Btrfs loop mount and btrfs-progs
"""Bounded Btrfs zstd maker, native proof, and pinned FUSE RO trial.

usage: e6-btrfs-zstd.py make OUTROOT
       e6-btrfs-zstd.py native ARTIFACT NEW_OUT
       e6-btrfs-zstd.py fuse LKLFUSE ARTIFACT NEW_OUT
Evidence directories are retained on success and failure.
"""
import errno
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import signal
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[2]
STAMP = 1700000000
DATA = (b'linuxfs-feature-zstd-' * 512) * 512
NAME = 'payload/compressible.bin'


def file_digest(path):
    h = hashlib.sha256()
    with Path(path).open('rb') as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def expected_manifest():
    return {'version': 1, 'maker': 'linux', 'variant': 'btrfs-zstd',
            'recipe_sha256': file_digest(__file__), 'directories': ['payload'],
            'entries': {NAME: {'size': len(DATA), 'sha256': hashlib.sha256(DATA).hexdigest(),
                               'mtime_ns': STAMP * 1000000000,
                               'xattrs': {'user.e6_maker': b'linux'.hex()}}}}


def read_manifest(path):
    def distinct(pairs):
        value = {}
        for key, item in pairs:
            if key in value:
                raise ValueError('duplicate manifest JSON key: ' + key)
            value[key] = item
        return value
    return json.loads(Path(path).read_text(), object_pairs_hook=distinct)


def attached(path):
    target = str(path)
    with open('/proc/mounts') as mounts:
        return any(line.split()[1] == target for line in mounts)


def run_checked(args, log, timeout):
    with Path(log).open('wb') as stream:
        try:
            result = subprocess.run(args, stdout=stream, stderr=subprocess.STDOUT,
                                    timeout=timeout, env=dict(os.environ, LC_ALL='C'))
        except subprocess.TimeoutExpired:
            raise RuntimeError('%s timed out; see %s' % (args[0], log))
    if result.returncode:
        raise RuntimeError('%s exited %d; see %s' % (args[0], result.returncode, log))


def require_clean_checker(log):
    lines = Path(log).read_text(errors='replace').splitlines()
    summary = [line for line in lines if re.fullmatch(r'found [0-9]+ bytes used, no error found', line)]
    diagnostic = r'\b(?:errors?|warnings?|corrupt(?:ion|ed)?s?|invalid|fail(?:ed|ure|ures)?|mismatch|inconsisten(?:t|cy))\b|\?[ \t]*no\b'
    if len(summary) != 1 or any(re.search(diagnostic, line, re.I)
                                for line in lines if line not in summary):
        raise RuntimeError('Btrfs checker did not give one clean result; see %s' % log)


def check_image(artifact):
    manifest_path = artifact / 'manifest.json'
    image = artifact / 'disk.img'
    if (not manifest_path.is_file() or not image.is_file() or
            manifest_path.is_symlink() or image.is_symlink()):
        raise RuntimeError('Btrfs maker image or manifest missing')
    if read_manifest(manifest_path) != expected_manifest():
        raise RuntimeError('Btrfs maker manifest differs from recipe')
    return image, manifest_path


def make(outroot):
    outroot.mkdir(parents=True, exist_ok=True)
    manifest = expected_manifest()
    artifact = outroot / ('btrfs-zstd-' + manifest['recipe_sha256'])
    if artifact.exists():
        check_image(artifact)
        return artifact
    trial = Path(tempfile.mkdtemp(prefix='.e6-btrfs-maker-', dir=outroot))
    mount = trial / 'mnt'
    mount.mkdir()
    image = trial / 'disk.img'
    error = None
    try:
        with image.open('wb') as stream:
            stream.truncate(256 * 1024 * 1024)
        run_checked(['mkfs.btrfs', '-f', str(image)], trial / 'mkfs.log', 40)
        run_checked(['mount', '-o', 'loop,rw,compress=zstd', str(image), str(mount)],
                    trial / 'mount.log', 30)
        if not attached(mount):
            raise RuntimeError('native Btrfs maker mount did not attach')
        (mount / 'payload').mkdir()
        file = mount / NAME
        with file.open('wb') as stream:
            stream.write(DATA)
            stream.flush()
            os.fsync(stream.fileno())
        os.setxattr(file, 'user.e6_maker', b'linux')
        os.utime(file, ns=(STAMP * 1000000000, STAMP * 1000000000))
        run_checked(['umount', str(mount)], trial / 'unmount.log', 30)
        if attached(mount):
            raise RuntimeError('native Btrfs maker mount remains')
        mount.rmdir()
        (trial / 'manifest.json').write_text(json.dumps(manifest, indent=2, sort_keys=True) + '\n')
        if artifact.exists():
            raise RuntimeError('Btrfs maker artifact appeared during build')
        trial.rename(artifact)
        return artifact
    except Exception as failure:
        error = str(failure)
        raise
    finally:
        if error:
            if attached(mount):
                try:
                    run_checked(['umount', str(mount)], trial / 'cleanup.log', 30)
                except Exception as cleanup:
                    error += '; cleanup: ' + str(cleanup)
            print('E6 Btrfs maker: %s; evidence retained at %s' % (error, trial), file=sys.stderr)


def check_tree(image, out, size):
    tree_log = out / 'tree.log'
    run_checked(['btrfs', 'inspect-internal', 'dump-tree', '-t', '5', str(image)], tree_log, 45)
    if tree_log.stat().st_size > 4 * 1024 * 1024:
        raise RuntimeError('Btrfs tree proof output too large')
    count = require_zstd_extent(tree_log.read_text(errors='replace'), 'compressible.bin', size)
    (out / 'extent-proof.txt').write_text('%d contiguous zstd extents bind %s\n' % (count, NAME))


def check_fs(image, out, label):
    log = out / ('checker-' + label + '.log')
    run_checked(['btrfs', 'check', '--readonly', str(image)], log, 90)
    require_clean_checker(log)


def native(artifact, out):
    out.mkdir(parents=True)
    image, manifest = check_image(artifact)
    original_sha256 = file_digest(image)
    check_fs(image, out, 'before')
    check_tree(image, out, len(DATA))
    mount = out / 'mnt'
    mount.mkdir()
    try:
        run_checked(['mount', '-t', 'btrfs', '-o', 'loop,ro', str(image), str(mount)],
                    out / 'mount.log', 30)
        if not attached(mount):
            raise RuntimeError('native Btrfs readback mount did not attach')
        run_checked([sys.executable, '-B', str(ROOT / 'tests/lib/e6-native-readback.py'),
                     str(mount), str(manifest)], out / 'readback.log', 30)
    finally:
        if attached(mount):
            run_checked(['umount', str(mount)], out / 'unmount.log', 30)
        if attached(mount):
            raise RuntimeError('native Btrfs readback mount remains')
        mount.rmdir()
    check_fs(image, out, 'after')
    if file_digest(image) != original_sha256:
        raise RuntimeError('native Btrfs read-only check changed maker image')
    return image, manifest


def fuse(binary, artifact, out):
    out.mkdir(parents=True)
    mount = out / 'mnt'
    mount.mkdir()
    result = {'status': 'failed', 'feature': 'btrfs zstd extent',
              'source_sha256': file_digest(__file__), 'binary': str(binary),
              'artifact': str(artifact), 'error': None}
    replay = ('#!/bin/sh\nset -eu\nD=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)\n'
              'O=$(mktemp -d "$D/replay.XXXXXX")\nrmdir "$O"\n'
              'exec python3 -B %s fuse %s %s "$O"\n' %
              tuple(shlex.quote(str(path)) for path in (Path(__file__).resolve(), binary, artifact)))
    (out / 'replay.sh').write_text(replay)
    (out / 'replay.sh').chmod(0o700)
    process = None
    error = None
    try:
        if not binary.is_file() or not os.access(binary, os.X_OK):
            raise RuntimeError('lklfuse binary missing or not executable')
        image, manifest = check_image(artifact)
        result.update(binary_sha256=file_digest(binary), image_sha256=file_digest(image),
                      manifest_sha256=file_digest(manifest))
        native(artifact, out / 'native-before')
        with (out / 'daemon.log').open('wb') as daemon_log:
            process = subprocess.Popen([str(binary), '-f', '-o', 'type=btrfs,ro',
                                        str(image), str(mount)], stdout=daemon_log,
                                       stderr=subprocess.STDOUT, start_new_session=True)
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline and not attached(mount):
                if process.poll() is not None:
                    break
                time.sleep(0.1)
            if not attached(mount):
                raise RuntimeError('Btrfs FUSE mount did not become ready')
            run_checked([sys.executable, '-B', str(ROOT / 'tests/lib/e6-native-readback.py'),
                         str(mount), str(manifest)], out / 'fuse-readback.log', 30)
            try:
                fd = os.open(str(mount / 'should-refuse'), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            except OSError as refusal:
                (out / 'write-refusal.log').write_text('%s\n' % errno.errorcode.get(refusal.errno, refusal.errno))
                if refusal.errno != errno.EROFS:
                    raise RuntimeError('Btrfs RO write gave %s, expected EROFS' % refusal.errno)
            else:
                os.close(fd)
                raise RuntimeError('Btrfs RO FUSE mount accepted a new file')
        run_checked(['fusermount3', '-u', str(mount)], out / 'fuse-unmount.log', 15)
        if attached(mount):
            raise RuntimeError('Btrfs FUSE mount remains after unmount')
        if process.wait(timeout=15) != 0:
            raise RuntimeError('lklfuse exited nonzero after unmount')
        process = None
        if file_digest(image) != result['image_sha256']:
            raise RuntimeError('Btrfs RO trial changed maker image')
        check_fs(image, out, 'after')
    except Exception as failure:
        error = str(failure)
    finally:
        if attached(mount):
            try:
                run_checked(['fusermount3', '-uz', str(mount)], out / 'fuse-cleanup.log', 15)
            except Exception as failure:
                error = (error + '; ' if error else '') + 'cleanup: ' + str(failure)
        if process is not None:
            try:
                rc = process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGTERM)
                try:
                    rc = process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    rc = process.wait(timeout=5)
                error = (error + '; ' if error else '') + 'daemon needed termination'
            if rc and not error:
                error = 'lklfuse exited %d' % rc
        if attached(mount):
            error = (error + '; ' if error else '') + 'Btrfs FUSE mount remains attached'
        else:
            try:
                mount.rmdir()
            except OSError as failure:
                error = (error + '; ' if error else '') + 'mountpoint removal: ' + str(failure)
        result['error'] = error
        result['status'] = 'failed' if error else 'passed'
        (out / 'result.json').write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
    if error:
        raise RuntimeError('%s; evidence retained at %s' % (error, out))
    return out


def main(argv):
    try:
        if len(argv) == 3 and argv[1] == 'make':
            print(make(Path(argv[2]).resolve()))
        elif len(argv) == 4 and argv[1] == 'native':
            native(Path(argv[2]).resolve(), Path(argv[3]).resolve())
            print('E6 Btrfs native zstd extent, manifest and checker passed')
        elif len(argv) == 5 and argv[1] == 'fuse':
            print('E6 Btrfs pinned RO trial passed; evidence at %s' %
                  fuse(Path(argv[2]).resolve(), Path(argv[3]).resolve(), Path(argv[4]).resolve()))
        else:
            print(__doc__, file=sys.stderr)
            return 2
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as failure:
        print('E6 Btrfs: %s' % failure, file=sys.stderr)
        return 1
    return 0


def require_zstd_extent(tree, name, size):
    """Bind one directory name to contiguous, actually compressed zstd extents."""
    if not isinstance(tree, str) or not name or not isinstance(size, int) or size <= 0:
        raise ValueError('invalid Btrfs tree proof input')
    items = re.split(r'(?=^[ \t]*item [0-9]+ key \()', tree, flags=re.M)
    names = []
    extents = []
    for item in items:
        first = re.match(r'^[ \t]*item [0-9]+ key \(([0-9]+) (DIR_ITEM|DIR_INDEX|EXTENT_DATA) ([0-9]+)\)', item)
        if not first:
            continue
        inode, kind, offset = int(first.group(1)), first.group(2), int(first.group(3))
        if kind in ('DIR_ITEM', 'DIR_INDEX'):
            if re.search(r'^\s*name: ' + re.escape(name) + r'\s*$', item, re.M):
                location = re.search(r'^\s*location key \(([0-9]+) INODE_ITEM 0\) type FILE\s*$', item, re.M)
                if not location:
                    raise ValueError('Btrfs name has no regular-file inode')
                names.append((kind, int(location.group(1))))
        else:
            extents.append((inode, offset, item))
    if len(names) != 2 or {kind for kind, _ in names} != {'DIR_ITEM', 'DIR_INDEX'}:
        raise ValueError('Btrfs target name is absent or ambiguous')
    ids = {inode for _, inode in names}
    if len(ids) != 1:
        raise ValueError('Btrfs target name points to two inodes')
    target = ids.pop()
    target_extents = sorted((offset, item) for inode, offset, item in extents if inode == target)
    if not target_extents:
        raise ValueError('Btrfs target has no file extent')
    cursor = 0
    for offset, item in target_extents:
        lines = [line.strip() for line in item.splitlines()]
        kinds = [line for line in lines if line.startswith('generation ')]
        disks = [line for line in lines if line.startswith('extent data disk byte ')]
        logicals = [line for line in lines if line.startswith('extent data offset ')]
        compressions = [line for line in lines if line.startswith('extent compression ')]
        if (offset != cursor or len(kinds) != 1 or
                not re.fullmatch(r'generation [0-9]+ type 1 \(regular\)', kinds[0])):
            raise ValueError('Btrfs target extent has a hole or unexpected type')
        if len(disks) != 1 or len(logicals) != 1 or compressions != ['extent compression 3 (zstd)']:
            raise ValueError('Btrfs target extent is not zstd')
        disk = re.fullmatch(r'extent data disk byte ([0-9]+) nr ([0-9]+)', disks[0])
        logical = re.fullmatch(r'extent data offset [0-9]+ nr ([0-9]+) ram ([0-9]+)', logicals[0])
        if not disk or not logical:
            raise ValueError('Btrfs target extent has malformed lengths')
        if int(disk.group(1)) <= 0 or not 0 < int(disk.group(2)) < int(logical.group(1)):
            raise ValueError('Btrfs target extent is not physically smaller')
        if int(logical.group(1)) != int(logical.group(2)):
            raise ValueError('Btrfs target extent logical and RAM lengths differ')
        cursor += int(logical.group(1))
    if cursor != size:
        raise ValueError('Btrfs compressed extents do not cover target file')
    return len(target_extents)


if __name__ == '__main__':
    sys.exit(main(sys.argv))
