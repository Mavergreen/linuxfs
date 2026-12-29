#!/usr/bin/env python3
# platform: host-agnostic -- first E1 prefix oracle uses Linux ext4 tools at runtime
"""crash-prefix-ext4.py FRESH_IMAGE WRITE_LOG CHECKPOINTS [--limit COUNT]

Replays every prefix into disposable copies. --limit is an explicitly focused
diagnostic run. This is the ext4 oracle prototype for E1.
"""
import bisect
import hashlib
import importlib.util
import json
import os
import subprocess
import sys
import tempfile


def driver():
    at = os.path.join(os.path.dirname(__file__), 'crash-log.py')
    spec = importlib.util.spec_from_file_location('crash_log', at)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def boundaries(entries, checks, logpath):
    expected = [('doc0 saved', 2), ('sub created', 3),
                ('doc0 renamed and saved', 5), ('doc1 saved', 7)]
    if [(c.get('label'), c.get('ack_ordinal')) for c in checks] != expected:
        raise ValueError('workload checkpoints do not name the expected fsync acknowledgments')
    markers = []
    with open(logpath, 'rb') as trace:
        for index, (kind, off, size, data) in enumerate(entries):
            if kind == b'A':
                trace.seek(data)
                markers.append((index + 1, off, trace.read(size)))
    if len(markers) != 7 or [off for _, off, _ in markers] != list(range(1, 8)):
        raise ValueError('write log must contain exactly seven ordered fsync acknowledgments')
    identities = [identity for _, _, identity in markers]
    expected_identities = [b'f:/doc0', b'd:/', b'd:/', b'd:/sub', b'd:/', b'f:/doc1', b'd:/']
    if identities != expected_identities:
        raise ValueError('fsync callback identity differs from workload: %r' % identities)
    prefixes = dict((ordinal, prefix) for prefix, ordinal, _ in markers)
    for check in checks:
        check['prefix'] = prefixes[check['ack_ordinal']]
    return checks


def run(args, timeout=30):
    return subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          timeout=timeout, check=False)


def read_file(image, name, scratch):
    destination = os.path.join(scratch, 'read-file')
    try:
        os.unlink(destination)
    except FileNotFoundError:
        pass
    p = run(['debugfs', '-R', 'dump /%s %s' % (name, destination), image])
    said = p.stdout.decode('utf-8', 'replace')
    if p.returncode:
        raise RuntimeError('debugfs dump failed: %s' % said)
    if not os.path.isfile(destination):
        if 'File not found by ext2_lookup' in said:
            return None
        raise RuntimeError('debugfs made no output for %s: %s' % (name, said))
    with open(destination, 'rb') as f:
        return hashlib.sha256(f.read()).hexdigest()


def is_dir(image, name):
    p = run(['debugfs', '-R', 'stat /%s' % name, image])
    said = p.stdout.decode('utf-8', 'replace')
    if p.returncode:
        raise RuntimeError('debugfs stat failed: %s' % said)
    if 'File not found by ext2_lookup' in said:
        return False
    if 'Type: directory' not in said:
        raise RuntimeError('debugfs did not find directory %s: %s' % (name, said))
    return True


def check_one(image, scratch, prefix, checks):
    journal = run(['e2fsck', '-E', 'journal_only', '-y', image])
    if journal.returncode not in (0, 1):
        raise RuntimeError('prefix %d: ext4 journal replay failed: %s' %
                           (prefix, journal.stdout.decode('utf-8', 'replace')[-400:]))
    checked = run(['e2fsck', '-fn', image])
    if checked.returncode:
        raise RuntimeError('prefix %d: ext4 checker found damage after journal replay: %s' %
                           (prefix, checked.stdout.decode('utf-8', 'replace')[-400:]))
    require_saved(prefix, checks, lambda name: read_file(image, name, scratch),
                  lambda name: is_dir(image, name))


def require_saved(prefix, checks, read, directory):
    labels = [c['prefix'] for c in checks]
    stage = bisect.bisect_right(labels, prefix) - 1
    # Probe every workload name even before its durability checkpoint. A
    # transient name may be absent, but an I/O error is never an absence.
    old = read('doc0')
    moved = read('sub/doc0')
    doc1 = read('doc1')
    sub = directory('sub')
    if stage < 0:
        return
    doc0 = checks[0]['files']['doc0']
    if stage >= 1 and not sub:
        raise RuntimeError('prefix %d: fsynced sub directory is absent' % prefix)
    if stage == 0:
        if old != doc0 or moved is not None:
            raise RuntimeError('prefix %d: saved doc0 is absent or changed: old=%s moved=%s' %
                               (prefix, old, moved))
    elif stage == 1:
        if (old, moved) not in ((doc0, None), (None, doc0)):
            raise RuntimeError('prefix %d: rename left neither or both names: old=%s moved=%s' %
                               (prefix, old, moved))
    elif old is not None or moved != doc0:
        raise RuntimeError('prefix %d: saved rename is absent or changed: old=%s moved=%s' %
                           (prefix, old, moved))
    if stage >= 3:
        if doc1 != checks[3]['files']['doc1']:
            raise RuntimeError('prefix %d: saved doc1 is absent or changed: %s' % (prefix, doc1))


def replay_prefixes(fresh, log, entries, checks, limit, keep=None):
    replay = driver()
    with tempfile.TemporaryDirectory(prefix='crash-prefix-ext4.') as scratch:
        for prefix in range(limit + 1):
            image = os.path.join(scratch, 'cut.img')
            replay.apply(log, fresh, image, prefix, entries)
            try:
                check_one(image, scratch, prefix, checks)
            except BaseException:
                if keep:
                    replay.apply(log, fresh, os.path.join(keep, 'failed-cut.img'), prefix, entries)
                    with open(os.path.join(keep, 'failed-prefix.txt'), 'x') as output:
                        output.write('%d\n' % prefix)
                raise
            finally:
                os.unlink(image)


def main(argv):
    if len(argv) not in (4, 6) or len(argv) == 6 and argv[4] != '--limit':
        raise SystemExit(__doc__)
    fresh, log, meta = argv[1:4]
    replay = driver()
    entries = replay.records(log)
    with open(meta) as f:
        checks = boundaries(entries, json.load(f)['checkpoints'], log)
    if len(checks) != 4:
        raise ValueError('expected all four workload checkpoints')
    focused = len(argv) == 6
    limit = min(int(argv[5]), len(entries)) if focused else len(entries)
    if limit < 0:
        raise ValueError('negative prefix limit')
    replay_prefixes(fresh, log, entries, checks, limit, os.environ.get('CRASH_CUT_KEEP'))
    print('ok - ext4: %s%d crash prefixes checked through journal, checker and independent reader' %
          ('focused: ' if focused else 'all ', limit + 1))
    print('# checkpoint record prefixes: %s' % [c['prefix'] for c in checks])


if __name__ == '__main__':
    try:
        main(sys.argv)
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as e:
        print('not ok - crash-prefix-ext4: %s' % e, file=sys.stderr)
        sys.exit(1)
