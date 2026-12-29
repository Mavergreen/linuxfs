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
                ('doc0 renamed and saved', 6), ('doc1 saved', 8)]
    if [(c.get('label'), c.get('ack_ordinal')) for c in checks] != expected:
        raise ValueError('workload checkpoints do not name the expected fsync acknowledgments')
    markers = []
    with open(logpath, 'rb') as trace:
        for index, (kind, off, size, data) in enumerate(entries):
            if kind == b'A':
                trace.seek(data)
                markers.append((index + 1, off, trace.read(size)))
    if len(markers) != 8 or [off for _, off, _ in markers] != list(range(1, 9)):
        raise ValueError('write log must contain exactly eight ordered fsync acknowledgments')
    parse_identity = driver().ack_identity
    identities = [parse_identity(identity) for _, _, identity in markers]
    expected_identities = [(b'f', b'/doc0'), (b'd', b'/'), (b'd', b'/'),
                           (b'f', b'/doc0'), (b'd', b'/sub'), (b'd', b'/'),
                           (b'f', b'/doc0'), (b'd', b'/')]
    if [(kind, path) for kind, _, path in identities] != expected_identities:
        raise ValueError('fsync callback open-path provenance differs from workload: %r' % identities)
    tokens = [identity[1] for identity in identities]
    if tokens[0] != tokens[3] or len({tokens[i] for i in (0, 1, 2, 4, 5, 6, 7)}) != 7:
        raise ValueError('fsync callbacks do not keep one token per workload open')
    prefixes = dict((ordinal, prefix) for prefix, ordinal, _ in markers)
    for check in checks:
        check['prefix'] = prefixes[check['ack_ordinal']]
    checks[0]['data_prefix'] = prefixes[1]
    checks[3]['data_prefix'] = prefixes[7]
    if not checks[0]['data_prefix'] < checks[0]['prefix'] or \
            not checks[2]['prefix'] < checks[3]['data_prefix'] < checks[3]['prefix']:
        raise ValueError('file fsync is outside its expected directory checkpoint window')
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
    first_data_prefix = checks[0].get('data_prefix')
    data_prefix = checks[3].get('data_prefix')
    if not isinstance(first_data_prefix, int) or not first_data_prefix < labels[0] or \
            not isinstance(data_prefix, int) or not labels[2] < data_prefix < labels[3]:
        raise ValueError('missing or misplaced file data acknowledgment')
    stage = bisect.bisect_right(labels, prefix) - 1
    # Probe every workload name even before its durability checkpoint. A
    # transient name may be absent, but an I/O error is never an absence.
    old = read('doc0')
    moved = read('sub/doc0')
    doc1 = read('doc1')
    sub = directory('sub')
    if prefix < data_prefix and doc1 is not None:
        raise RuntimeError('prefix %d: new file appears before its fsync and rename' % prefix)
    doc0 = checks[0]['files']['doc0']
    # spec: crash-workload.py -- A1..A2 file bytes (name optional); A2 old
    # name; A3 sub exists before rename; A4 same file handle after rename;
    # A5 sub sync; A6 old name gone; A7 new file bytes (name optional);
    # A8 new name. Later prefixes may include operations after each marker.
    if prefix < labels[0]:
        if moved is not None or sub:
            raise RuntimeError('prefix %d: sub appears before mkdir' % prefix)
        if prefix >= first_data_prefix and old is not None and old != doc0:
            raise RuntimeError('prefix %d: first fsynced file has wrong bytes' % prefix)
    if stage < 0:
        return
    if stage >= 1 and not sub:
        raise RuntimeError('prefix %d: fsynced sub directory is absent' % prefix)
    if stage == 0:
        if prefix == labels[0] and sub:
            raise RuntimeError('prefix %d: sub exists before mkdir' % prefix)
        if old != doc0 or moved is not None:
            raise RuntimeError('prefix %d: saved doc0 is absent or changed: old=%s moved=%s' %
                               (prefix, old, moved))
    elif stage == 1:
        if prefix == labels[1] and (old != doc0 or moved is not None):
            raise RuntimeError('prefix %d: rename appears before its call' % prefix)
        if (old, moved) not in ((doc0, None), (None, doc0)):
            raise RuntimeError('prefix %d: rename left neither or both names: old=%s moved=%s' %
                               (prefix, old, moved))
    elif stage == 2:
        if moved != doc0:
            raise RuntimeError('prefix %d: saved rename is absent or changed: moved=%s' %
                               (prefix, moved))
        if prefix == labels[2] and old is not None:
            raise RuntimeError('prefix %d: old name exists at the acknowledged rename checkpoint' % prefix)
        if prefix >= data_prefix:
            new_data = checks[3]['files']['doc1']
            if prefix == data_prefix and doc1 is not None:
                raise RuntimeError('prefix %d: new name appears before its rename' % prefix)
            if old is not None and doc1 is not None:
                raise RuntimeError('prefix %d: new file has two names during one rename' % prefix)
            if (old is not None and old != new_data) or (doc1 is not None and doc1 != new_data):
                raise RuntimeError('prefix %d: surviving fsynced new file has wrong content' % prefix)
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
