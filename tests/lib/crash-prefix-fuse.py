#!/usr/bin/env python3
# platform: host-agnostic -- replay E1 cut images through LKL and an independent native checker
"""crash-prefix-fuse.py FS FRESH_IMAGE WRITE_LOG CHECKPOINTS LKLFUSE [--limit COUNT]

Every crash prefix is remounted and checked against acknowledged names and
bytes. --limit is an explicitly focused diagnostic run. On a failure the cut
image and daemon log stay in the printed scratch directory for investigation.
"""
import errno
import hashlib
import importlib.util
import json
import os
import re
import signal
import shutil
import stat
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
MAGIC = '65735546'
FILESYSTEMS = ('btrfs', 'xfs', 'f2fs', 'ntfs', 'exfat', 'vfat', 'apfs')


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def command(args, timeout=30):
    return subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          timeout=timeout, check=False)


def read_timeout(_signal, _frame):
    raise RuntimeError('FUSE content oracle timed out')


def mounted(mount):
    try:
        return command(['stat', '-f', '-c', '%t', mount], 5).stdout.decode('ascii').strip() == MAGIC
    except subprocess.TimeoutExpired:
        return False


def attached(mount):
    with open('/proc/mounts') as mounts:
        return any(line.split()[1] == mount for line in mounts)


def read_name(mount, name):
    path = os.path.join(mount, name)
    try:
        fd = os.open(path, os.O_RDONLY)
    except OSError as e:
        if e.errno == errno.ENOENT:
            return None
        raise
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise RuntimeError('%s is not a regular file' % name)
        digest = hashlib.sha256()
        while True:
            data = os.read(fd, 1024 * 1024)
            if not data:
                break
            digest.update(data)
        return digest.hexdigest()
    finally:
        os.close(fd)


def directory(mount, name):
    try:
        kind = os.stat(os.path.join(mount, name)).st_mode
    except OSError as e:
        if e.errno == errno.ENOENT:
            return False
        raise
    return stat.S_ISDIR(kind)


def checker_ok(fs, result):
    if result.returncode == 0:
        return True
    if fs != 'vfat' or result.returncode != 1:
        return False
    # fsck.fat -n returns 1 for the dirty bit alone. Accept exactly that
    # diagnostic; any additional repair, cluster error, or read error fails.
    lines = [line for line in result.stdout.decode('utf-8', 'replace').splitlines() if line]
    return (len(lines) == 5 and lines[0].startswith('fsck.fat ')
            and lines[1] == 'Dirty bit is set. Fs was not properly unmounted and some data may be corrupt.'
            and lines[2] == ' Automatically removing dirty bit.'
            and lines[3] == 'Leaving filesystem unchanged.'
            and re.fullmatch(r'.+: [0-9]+ files, [0-9]+/[0-9]+ clusters', lines[4]) is not None)


def remount(fs, image, lklfuse, scratch, oracle, prefix, checks):
    mount = os.path.join(scratch, 'mount')
    os.mkdir(mount, 0o755)
    logpath = os.path.join(scratch, 'daemon.log')
    options = 'type=' + ('ntfs3' if fs == 'ntfs' else fs) + (',opts=readwrite' if fs == 'apfs' else '')
    process = None
    failed = None
    try:
        # FAT/exFAT have no journal replay. Check the untouched cut before the
        # LKL mount can change it; only FAT's exact dirty-bit result is allowed.
        if fs in ('vfat', 'exfat'):
            before = command(['sh', os.path.join(ROOT, 'tests/lib/check-fs.sh'), fs, image], 60)
            if not checker_ok(fs, before):
                raise RuntimeError('prefix %d: %s checker before remount: %s' %
                                   (prefix, fs, before.stdout.decode('utf-8', 'replace')[-500:]))
        with open(logpath, 'wb') as log:
            process = subprocess.Popen([lklfuse, '-f', '-o', options, image, mount],
                                       stdout=log, stderr=subprocess.STDOUT)
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline:
                if process.poll() is not None:
                    break
                if mounted(mount):
                    break
                time.sleep(0.1)
            if not mounted(mount):
                raise RuntimeError('prefix %d: %s would not remount; see %s' % (prefix, fs, logpath))
            previous = signal.signal(signal.SIGALRM, read_timeout)
            signal.alarm(30)
            try:
                oracle.require_saved(prefix, checks, lambda name: read_name(mount, name),
                                     lambda name: directory(mount, name))
            finally:
                signal.alarm(0)
                signal.signal(signal.SIGALRM, previous)
    except BaseException as e:
        failed = e
    finally:
        if attached(mount):
            try:
                unmount = command(['fusermount3', '-u', mount], 30)
                if unmount.returncode:
                    command(['fusermount3', '-uz', mount], 10)
            except subprocess.TimeoutExpired:
                try:
                    command(['fusermount3', '-uz', mount], 10)
                except subprocess.TimeoutExpired:
                    pass
        if process is not None:
            try:
                rc = process.wait(timeout=30)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=10)
                rc = -9
            if rc and failed is None:
                failed = RuntimeError('prefix %d: %s daemon exited %d; see %s' % (prefix, fs, rc, logpath))
        if attached(mount):
            raise RuntimeError('prefix %d: %s mount remains at %s; image preserved' % (prefix, fs, mount))
        os.rmdir(mount)
    if failed is not None:
        raise failed
    checked = command(['sh', os.path.join(ROOT, 'tests/lib/check-fs.sh'), fs, image], 60)
    if not checker_ok(fs, checked):
        raise RuntimeError('prefix %d: %s checker after remount: %s' %
                           (prefix, fs, checked.stdout.decode('utf-8', 'replace')[-500:]))


def main(argv):
    if len(argv) not in (6, 8) or len(argv) == 8 and argv[6] != '--limit':
        raise ValueError(__doc__)
    fs, fresh, log, meta, lklfuse = argv[1:6]
    if fs not in FILESYSTEMS:
        raise ValueError('unsupported filesystem %s' % fs)
    replay = load('crash_log', os.path.join(os.path.dirname(__file__), 'crash-log.py'))
    oracle = load('crash_oracle', os.path.join(os.path.dirname(__file__), 'crash-prefix-ext4.py'))
    entries = replay.records(log)
    with open(meta) as f:
        checks = oracle.boundaries(entries, json.load(f)['checkpoints'], log)
    if len(checks) != 4:
        raise ValueError('expected all four workload checkpoints')
    focused = len(argv) == 8
    limit = min(int(argv[7]), len(entries)) if focused else len(entries)
    if limit < 0:
        raise ValueError('negative prefix limit')
    scratch = tempfile.mkdtemp(prefix='crash-prefix-%s.' % fs)
    failed = True
    try:
        for prefix in range(limit + 1):
            image = os.path.join(scratch, 'cut.img')
            replay.apply(log, fresh, image, prefix, entries)
            remount(fs, image, lklfuse, scratch, oracle, prefix, checks)
            os.unlink(image)
        failed = False
    finally:
        if failed:
            print('# failure image and daemon log preserved at %s' % scratch, file=sys.stderr)
        else:
            shutil.rmtree(scratch)
    print('ok - %s: %s%d crash prefixes remounted, contents checked, native checker clean' %
          (fs, 'focused: ' if focused else 'all ', limit + 1))
    print('# checkpoint record prefixes: %s' % [c['prefix'] for c in checks])


if __name__ == '__main__':
    try:
        main(sys.argv)
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as e:
        print('not ok - crash-prefix-fuse: %s' % e, file=sys.stderr)
        sys.exit(1)
