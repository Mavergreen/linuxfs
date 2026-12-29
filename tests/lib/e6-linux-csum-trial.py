#!/usr/bin/env python3
# platform: Linux -- privileged build container with loop mounts and /dev/fuse
"""One E6 Linux maker and linuxfs read-only trial.

usage: e6-linux-csum-trial.py LKLFUSE ARTIFACT_DIR NEW_OUTPUT_DIR
The output directory is retained on success and failure with logs and replay.sh.
The historical filename also serves ext2 and ext3 variants so earlier replays work.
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
import time


ROOT = Path(__file__).resolve().parents[2]


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def run_checked(args, log, timeout):
    with log.open('wb') as output:
        try:
            result = subprocess.run(args, stdout=output, stderr=subprocess.STDOUT,
                                    timeout=timeout, check=False,
                                    env=dict(os.environ, LC_ALL='C'))
        except subprocess.TimeoutExpired:
            raise RuntimeError('%s timed out; see %s' % (args[0], log))
    if result.returncode:
        raise RuntimeError('%s exited %d; see %s' % (args[0], result.returncode, log))


def attached(path):
    target = str(path)
    with open('/proc/mounts') as mounts:
        return any(line.split()[1] == target for line in mounts)


def main(argv):
    if len(argv) != 4:
        print(__doc__, file=sys.stderr)
        return 2
    binary, artifact, out = map(lambda value: Path(value).resolve(), argv[1:])
    if out.exists():
        print('E6 Linux feature: output already exists: %s' % out, file=sys.stderr)
        return 2
    out.mkdir(parents=True)
    mount = out / 'mnt'
    mount.mkdir(mode=0o755)
    manifest = artifact / 'manifest.json'
    image = artifact / 'disk.img'
    result = {'status': 'failed', 'feature': None,
              'binary': str(binary), 'artifact': str(artifact),
              'source_sha256': digest(Path(__file__)), 'error': None}
    process = None
    error = None
    replay = ('#!/bin/sh\nset -eu\nD=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)\n'
              'O=$(mktemp -d "$D/replay.XXXXXX")\nrmdir "$O"\n'
              'exec python3 -B %s %s %s "$O"\n' %
              tuple(shlex.quote(str(path)) for path in (Path(__file__).resolve(), binary, artifact)))
    (out / 'replay.sh').write_text(replay)
    (out / 'replay.sh').chmod(0o700)
    try:
        if not binary.is_file() or not os.access(binary, os.X_OK):
            raise RuntimeError('lklfuse binary missing or not executable')
        if not image.is_file() or not manifest.is_file():
            raise RuntimeError('maker image or manifest missing')
        maker = json.loads(manifest.read_text())
        variant = maker.get('variant')
        if maker.get('maker') != 'linux' or variant not in ('ext4-metadata-csum-seed', 'ext3-journal', 'ext2-basic'):
            raise RuntimeError('wrong maker or variant')
        result['feature'] = {'ext3-journal': 'ext3 journal',
                             'ext2-basic': 'ext2 basic',
                             'ext4-metadata-csum-seed': 'ext4 metadata_csum_seed'}[variant]
        result.update(binary_sha256=digest(binary), image_sha256=digest(image),
                      manifest_sha256=digest(manifest))
        run_checked(['sh', str(ROOT / 'tests/lib/e6-linux-native.sh'), str(artifact)],
                    out / 'native-before.log', 90)
        run_checked(['dumpe2fs', '-h', str(image)], out / 'dumpe2fs.log', 20)
        header = (out / 'dumpe2fs.log').read_text()
        if variant == 'ext4-metadata-csum-seed':
            if not re.search(r'^Filesystem features:.*\bmetadata_csum_seed\b', header, re.M):
                raise RuntimeError('maker feature bit missing')
            if not re.search(r'^Checksum seed:\s+0x[0-9a-fA-F]+\s*$', header, re.M):
                raise RuntimeError('maker checksum seed missing')
        elif variant == 'ext3-journal':
            feature_lines = re.findall(r'^Filesystem features:[^\r\n]*$', header, re.M)
            expected = 'has_journal ext_attr resize_inode dir_index filetype sparse_super large_file'.split()
            if len(feature_lines) != 1 or feature_lines[0].split(':', 1)[1].split() != expected:
                raise RuntimeError('maker ext3 image differs from measured feature set')
            if not re.search(r'^Journal inode:\s+8\s*$', header, re.M):
                raise RuntimeError('maker ext3 journal inode missing')
        else:
            feature_lines = re.findall(r'^Filesystem features:[^\r\n]*$', header, re.M)
            expected = 'ext_attr resize_inode dir_index filetype sparse_super large_file'.split()
            if len(feature_lines) != 1 or feature_lines[0].split(':', 1)[1].split() != expected:
                raise RuntimeError('maker ext2 image differs from measured feature set')
            if re.search(r'^Journal inode:', header, re.M):
                raise RuntimeError('maker ext2 image has a journal inode')

        with (out / 'daemon.log').open('wb') as daemon_log:
            process = subprocess.Popen([str(binary), '-f', '-o', 'type=ext4,ro',
                                        str(image), str(mount)], stdout=daemon_log,
                                       stderr=subprocess.STDOUT, start_new_session=True)
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline and not attached(mount):
                if process.poll() is not None:
                    break
                time.sleep(0.1)
            if not attached(mount):
                raise RuntimeError('FUSE mount did not become ready')
            run_checked(['python3', '-B', str(ROOT / 'tests/lib/e6-native-readback.py'),
                         str(mount), str(manifest)], out / 'fuse-readback.log', 30)
            try:
                fd = os.open(str(mount / 'should-refuse'), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            except OSError as refusal:
                (out / 'write-refusal.log').write_text('%s\n' % errno.errorcode.get(refusal.errno, refusal.errno))
                if refusal.errno != errno.EROFS:
                    raise RuntimeError('read-only write gave %s, expected EROFS' % refusal.errno)
            else:
                os.close(fd)
                raise RuntimeError('read-only FUSE mount accepted a new file')
        run_checked(['fusermount3', '-u', str(mount)], out / 'fuse-unmount.log', 15)
        if attached(mount):
            raise RuntimeError('FUSE mount remains after unmount')
        if process.wait(timeout=15) != 0:
            raise RuntimeError('lklfuse exited nonzero after unmount')
        process = None
        if digest(image) != result['image_sha256']:
            raise RuntimeError('read-only trial changed maker image')
        checker_log = out / 'checker-after.log'
        run_checked(['e2fsck', '-fn', str(image)], checker_log, 90)
        if re.search(r'[?][ \t]*no(?:\s|$)', checker_log.read_text(errors='replace'), re.I):
            raise RuntimeError('unresolved e2fsck prompt despite rc0; see %s' % checker_log)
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
            error = (error + '; ' if error else '') + 'FUSE mount remains attached'
        else:
            try:
                mount.rmdir()
            except OSError as failure:
                error = (error + '; ' if error else '') + 'mountpoint removal: ' + str(failure)
        result['error'] = error
        result['status'] = 'failed' if error else 'passed'
        (out / 'result.json').write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
    if error:
        print('E6 Linux feature: %s; evidence retained at %s' % (error, out), file=sys.stderr)
        return 1
    print('E6 Linux feature: native maker, RO linuxfs manifest, EROFS, and checker passed; evidence at %s' % out)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
