#!/bin/sh
# platform: host-agnostic -- on Linux, the E1 write recorder logs exact successful writes and flushes on the selected image alone
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
W=$(mktemp -d "${TMPDIR:-/tmp}/record-shim-test.XXXXXX") || exit 1
trap 'rm -rf "${W:?}"' EXIT
CC=${CC:-cc}
"$CC" -std=gnu99 -Wall -Wextra -Werror -fPIC -shared -o "$W/recorder.so" "$ROOT/tests/lib/record-shim.c" -ldl -pthread || exit 1
"$CC" -std=gnu99 -Wall -Wextra -Werror -o "$W/fixture" "$ROOT/tests/lib/record-shim-test.c" -ldl || exit 1
truncate -s 64 "$W/image"
truncate -s 64 "$W/other"
LINUXFS_RECORD_IMAGE="$W/image" LINUXFS_RECORD_LOG="$W/trace" LD_PRELOAD="$W/recorder.so" \
  "$W/fixture" "$W/image" "$W/other" || exit 1
python3 -I - "$W/trace" "$W/image" "$W/other" <<'PY'
import struct, sys
with open(sys.argv[1], 'rb') as f:
    got = []
    while True:
        h = f.read(24)
        if not h:
            break
        assert len(h) == 24 and h[:4] == b'LFS1' and h[5:8] == b'\0' * 3, repr(h)
        off, size = struct.unpack('<qQ', h[8:])
        data = f.read(size)
        assert len(data) == size
        got.append((h[4:5], off, data))
assert got == [(b'W', 7, b'abc'), (b'W', 20, b'defgh'), (b'D', 0, b''), (b'F', 0, b'')], got
with open(sys.argv[2], 'rb') as f:
    b = f.read()
assert b[7:10] == b'abc' and b[20:25] == b'defgh'
with open(sys.argv[3], 'rb') as f:
    assert f.read()[3:15] == b'not-recorded'
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 1 - target writes and flushes are exact and unrelated operations are absent'; else echo 'not ok 1 - target writes and flushes are exact and unrelated operations are absent'; fi
[ "$r" = 0 ] || { echo '1..1'; exit "$r"; }
python3 -I - "$ROOT/tests/lib/crash-log.py" "$W" <<'PY'
import json, os, struct, subprocess, sys
driver, root = sys.argv[1:]
trace = os.path.join(root, 'trace')
summary = json.loads(subprocess.check_output([sys.executable, driver, 'summary', trace]))
assert (summary['records'], summary['writes'], summary['flushes']) == (4, 2, 2), summary
base = os.path.join(root, 'fresh-image')
with open(base, 'wb') as f:
    f.write(b'\0' * 64)
for prefix in (0, 1, 2, 3, 4):
    target = os.path.join(root, 'copy-%d' % prefix)
    subprocess.check_call([sys.executable, driver, 'apply', trace, base, target, str(prefix)])
    with open(target, 'rb') as f:
        content = f.read()
    want = bytearray(64)
    if prefix >= 1:
        want[7:10] = b'abc'
    if prefix >= 2:
        want[20:25] = b'defgh'
    assert content == bytes(want), prefix
with open(trace, 'rb') as f:
    short = f.read()[:-1]
damaged = os.path.join(root, 'short-log')
with open(damaged, 'wb') as f:
    f.write(short)
assert subprocess.call([sys.executable, driver, 'summary', damaged], stdout=subprocess.PIPE, stderr=subprocess.PIPE) != 0
with open(trace, 'rb') as f:
    outside = bytearray(f.read())
outside[8:16] = struct.pack('<q', 63)
bad_range = os.path.join(root, 'out-of-range-log')
with open(bad_range, 'wb') as f:
    f.write(outside)
bad_output = os.path.join(root, 'out-of-range-copy')
assert subprocess.call([sys.executable, driver, 'apply', bad_range, base, bad_output, '1'],
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE) != 0
assert not os.path.exists(bad_output)
existing = os.path.join(root, 'existing-image')
with open(existing, 'wb') as f:
    f.write(b'keep')
assert subprocess.call([sys.executable, driver, 'apply', trace, base, existing, '1'],
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE) != 0
with open(existing, 'rb') as f:
    assert f.read() == b'keep'
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 2 - every log prefix replays, and a partial record is refused'; else echo 'not ok 2 - every log prefix replays, and a partial record is refused'; fi
[ "$r" = 0 ] || { echo '1..2'; exit "$r"; }
truncate -s 64 "$W/same-image"
LINUXFS_RECORD_IMAGE="$W/same-image" LINUXFS_RECORD_LOG="$W/same-image" LD_PRELOAD="$W/recorder.so" \
  "$W/fixture" "$W/same-image" "$W/other" > "$W/same-out" 2>&1
r=$?
if [ "$r" = 125 ] && [ "$(wc -c < "$W/same-image" | tr -d ' ')" = 64 ]; then
  echo 'ok 3 - a log that names the image is refused before changing it'
  r=0
else
  echo 'not ok 3 - a log that names the image is refused before changing it'
  r=1
fi
bad=$r
cp "$W/trace" "$W/trace-before"
cp "$W/image" "$W/repeat-image"
LINUXFS_RECORD_IMAGE="$W/repeat-image" LINUXFS_RECORD_LOG="$W/trace" LD_PRELOAD="$W/recorder.so" \
  "$W/fixture" "$W/repeat-image" "$W/other" > "$W/repeat-out" 2>&1
r=$?
if [ "$r" = 125 ] && cmp -s "$W/trace" "$W/trace-before"; then
  echo 'ok 4 - an existing trace is refused rather than mixed with a new run'
else
  echo 'not ok 4 - an existing trace is refused rather than mixed with a new run'
  bad=1
fi
truncate -s 64 "$W/move-image"
LINUXFS_RECORD_IMAGE="$W/move-image" LINUXFS_RECORD_LOG="$W/move-trace" LD_PRELOAD="$W/recorder.so" \
  "$W/fixture" "$W/move-image" "$W/other" "$W/moved-image" > "$W/move-out" 2>&1
r=$?
if [ "$r" = 0 ] && python3 -I - "$ROOT/tests/lib/crash-log.py" "$W/move-trace" <<'PY'
import json, subprocess, sys
s = json.loads(subprocess.check_output([sys.executable, sys.argv[1], 'summary', sys.argv[2]]))
if (s['records'], s['writes'], s['flushes']) != (4, 2, 2):
    raise RuntimeError('writes after renaming the open image were lost: %r' % s)
PY
then
  echo 'ok 5 - moving an open image path cannot silently stop the trace'
else
  echo 'not ok 5 - moving an open image path cannot silently stop the trace'
  bad=1
fi
for n in 1 2 3; do
  mkdir "$W/workload-$n"
  : > "$W/workload-$n.trace"
done
python3 -I "$ROOT/tests/lib/crash-workload.py" "$W/workload-1" "$W/workload-1.trace" "$W/workload-1.json" 17 || exit 1
python3 -I "$ROOT/tests/lib/crash-workload.py" "$W/workload-2" "$W/workload-2.trace" "$W/workload-2.json" 17 || exit 1
python3 -I "$ROOT/tests/lib/crash-workload.py" "$W/workload-3" "$W/workload-3.trace" "$W/workload-3.json" 18 || exit 1
python3 -I - "$W" <<'PY'
import hashlib, json, os, sys
root = sys.argv[1]
def read(n):
    with open(os.path.join(root, 'workload-%d.json' % n)) as f:
        return json.load(f)
a, b, c = read(1), read(2), read(3)
assert a == b
assert [x['files'] for x in a['checkpoints']] != [x['files'] for x in c['checkpoints']]
checks = a['checkpoints']
assert [c['label'] for c in checks] == [
    'doc0 saved', 'sub created', 'doc0 renamed and saved', 'doc1 saved']
assert [sorted(c['files']) for c in checks] == [
    ['doc0'], ['doc0'], ['sub/doc0'], ['doc1', 'sub/doc0']]
assert [c['ack_ordinal'] for c in checks] == [2, 3, 6, 8]
for name, digest in checks[-1]['files'].items():
    with open(os.path.join(root, 'workload-1', name), 'rb') as f:
        assert hashlib.sha256(f.read()).hexdigest() == digest, name
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 6 - seeded workload records each fsynced name and content'; else echo 'not ok 6 - seeded workload records each fsynced name and content'; bad=1; fi
python3 -I - "$ROOT/tests/lib/crash-log.py" "$ROOT/tests/lib/crash-prefix-ext4.py" "$W/trace" "$W/ack-synthetic.trace" <<'PY'
import importlib.util, os, struct, sys
def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    obj = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(obj)
    return obj
log, engine, trace, synthetic = sys.argv[1:]
oracle = load('crash_engine', engine)
labels = ['doc0 saved', 'sub created', 'doc0 renamed and saved', 'doc1 saved']
checks = [{'label': label, 'ack_ordinal': ordinal, 'files': {'doc0': 'saved', 'doc1': 'second'}}
          for label, ordinal in zip(labels, (2, 3, 6, 8))]
def make(path, items):
    with open(path, 'wb') as stream:
        for kind, off, payload in items:
            stream.write(struct.pack('<4sB3xqQ', b'LFS1', ord(kind), off, len(payload)))
            stream.write(payload)
# W,F,A,W is the red window: a cut after A must check the promise even if
# the following write damages it before a delayed trace-size sample.
items = [(b'W', 0, b'x'), (b'F', 0, b''), (b'A', 1, b'f#1:/doc0'),
         (b'A', 2, b'd#2:/'), (b'W', 1, b'y')]
items += [(b'A', i, path) for i, path in enumerate((b'd#3:/', b'f#1:/doc0', b'd#4:/sub',
                                                    b'd#5:/', b'f#6:/doc0', b'd#7:/'), 3)]
make(synthetic, items)
entries = load('crash_log', log).records(synthetic)
assert [c['prefix'] for c in oracle.boundaries(entries, checks, synthetic)] == [4, 6, 9, 11]
for cut in (4, 5):
    try:
        oracle.require_saved(cut, checks, lambda name: None, lambda name: False)
    except RuntimeError:
        pass
    else:
        raise AssertionError('post-ack cut %d with missing saved content was accepted' % cut)
for suffix, bad_items in (('missing', items[:-1]), ('extra', items + [(b'A', 9, b'd#8:/')])):
    bad_path = os.path.join(os.path.dirname(synthetic), 'ack-' + suffix + '.trace')
    make(bad_path, bad_items)
    try: oracle.boundaries(load('crash_log_again', log).records(bad_path), checks, bad_path)
    except ValueError: pass
    else: raise AssertionError('missing or extra ack accepted')
assert len(load('crash_log', log).records(trace)) == 4
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 7 - exact ack markers activate saved content and reject missing or extra callbacks'; else echo 'not ok 7 - exact ack markers activate saved content and reject missing or extra callbacks'; bad=1; fi
python3 -I - "$ROOT/tests/lib/crash-prefix-ext4.py" "$W" <<'PY'
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location('engine', sys.argv[1])
e = importlib.util.module_from_spec(spec)
spec.loader.exec_module(e)
class Result:
    returncode = 0
    stdout = b''
e.run = lambda *args, **kwargs: Result()
actual_read = e.read_file
checks = [{'prefix': i, 'files': {'doc0': 'saved', 'doc1': 'second'}} for i in (2, 4, 6, 12)]
checks[0]['data_prefix'] = 1
checks[3]['data_prefix'] = 10
def case(prefix, files, directory=True, passes=True):
    e.read_file = lambda image, name, scratch: files.get(name)
    e.is_dir = lambda image, name: directory
    try:
        e.check_one('unused', sys.argv[2], prefix, checks)
    except RuntimeError:
        if passes:
            raise
    else:
        if not passes:
            raise AssertionError('bad saved state accepted: %r %r' % (prefix, files))
case(2, {'doc0': 'saved'}, directory=False)
case(4, {'doc0': 'saved'})
case(5, {'doc0': 'saved'})
case(5, {'sub/doc0': 'saved'})
case(5, {}, passes=False)
case(5, {'doc0': 'saved', 'sub/doc0': 'saved'}, passes=False)
case(4, {'doc0': 'saved'}, directory=False, passes=False)
case(6, {'sub/doc0': 'saved'})
case(6, {'doc0': 'saved'}, passes=False)
case(6, {'doc0': 'new-or-partial', 'sub/doc0': 'saved'}, passes=False)
case(6, {'sub/doc0': 'saved', 'doc1': 'second'}, passes=False)
case(7, {'doc0': 'new-or-partial', 'sub/doc0': 'saved'})
case(7, {'sub/doc0': 'saved', 'doc1': 'second'}, passes=False)
case(10, {'doc0': 'new-or-partial', 'sub/doc0': 'saved'}, passes=False)
case(10, {'doc0': 'second', 'sub/doc0': 'saved'})
case(10, {'sub/doc0': 'saved', 'doc1': 'second'}, passes=False)
case(11, {'sub/doc0': 'saved', 'doc1': 'second'})
case(11, {'sub/doc0': 'saved', 'doc1': 'wrong'}, passes=False)
case(11, {'doc0': 'second', 'sub/doc0': 'saved', 'doc1': 'second'}, passes=False)
case(12, {'sub/doc0': 'saved', 'doc1': 'second'})
case(12, {'doc0': 'new-or-partial', 'sub/doc0': 'saved', 'doc1': 'second'}, passes=False)
case(12, {'sub/doc0': 'saved'}, passes=False)
e.read_file = lambda image, name, scratch: (_ for _ in ()).throw(RuntimeError('read failed'))
try:
    e.check_one('unused', sys.argv[2], 0, checks)
except RuntimeError:
    pass
else:
    raise AssertionError('an early-prefix read failure was accepted')
class Failed:
    returncode = 1
    stdout = b'reader failed'
e.run = lambda *args, **kwargs: Failed()
e.read_file = actual_read
try:
    e.read_file('unused', 'doc0', sys.argv[2])
except RuntimeError:
    pass
else:
    raise AssertionError('reader failure was accepted as an absent file')
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 8 - missing, double and unreadable saved names are rejected'; else echo 'not ok 8 - missing, double and unreadable saved names are rejected'; bad=1; fi
python3 -I - "$ROOT/tests/lib/crash-prefix-fuse.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location('fuse_oracle', sys.argv[1])
oracle = importlib.util.module_from_spec(spec)
spec.loader.exec_module(oracle)
class Result:
    def __init__(self, code, output):
        self.returncode = code
        self.stdout = output.encode('utf-8')
dirty = ('fsck.fat 4.2 (2021-01-31)\n'
         'Dirty bit is set. Fs was not properly unmounted and some data may be corrupt.\n'
         ' Automatically removing dirty bit.\n\nLeaving filesystem unchanged.\n'
         '/cut.img: 0 files, 0/65399 clusters\n')
assert oracle.checker_ok('vfat', Result(1, dirty))
assert oracle.checker_ok('vfat', Result(0, 'clean'))
assert not oracle.checker_ok('exfat', Result(1, dirty))
assert not oracle.checker_ok('vfat', Result(1, dirty.replace('Leaving filesystem unchanged.',
    'Contains a free cluster (3). Assuming EOF.\nLeaving filesystem unchanged.')))
assert not oracle.checker_ok('vfat', Result(2, dirty))
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 9 - only the measured FAT dirty-bit checker result is allowed'; else echo 'not ok 9 - only the measured FAT dirty-bit checker result is allowed'; bad=1; fi
truncate -s 64 "$W/ack-image"
LINUXFS_RECORD_IMAGE="$W/ack-image" LINUXFS_RECORD_LOG="$W/ack-trace" LD_PRELOAD="$W/recorder.so" \
  "$W/fixture" "$W/ack-image" "$W/other" - acks || exit 1
python3 -I - "$ROOT/tests/lib/crash-log.py" "$W" <<'PY'
import json, os, struct, subprocess, sys
driver, root = sys.argv[1:]
trace = os.path.join(root, 'ack-trace')
def call(*args):
    return subprocess.run([sys.executable, driver, *args], capture_output=True)
summary = json.loads(subprocess.check_output([sys.executable, driver, 'summary', trace]))
assert (summary['records'], summary['writes'], summary['flushes'], summary['acks']) == (6, 2, 2, 2), summary
with open(trace, 'rb') as f:
    records = []
    while h := f.read(24):
        assert len(h) == 24
        kind, ordinal, size = h[4:5], *struct.unpack('<qQ', h[8:])
        payload = f.read(size)
        records.append((kind, ordinal, size, payload))
        assert len(payload) == size
assert [x[0] for x in records] == [b'W', b'W', b'D', b'A', b'F', b'A'], records
assert [x[1] for x in records if x[0] == b'A'] == [1, 2], records
assert [x[3] for x in records if x[0] == b'A'] == [b'f#1:/doc0', b'd#2:/'], records
import importlib.util
spec = importlib.util.spec_from_file_location('ack_identity_log', driver)
log = importlib.util.module_from_spec(spec)
spec.loader.exec_module(log)
for malformed in (b'f:/doc0', b'f#0:/doc0', b'f#01:/doc0',
                  b'f#18446744073709551616:/doc0', b'f#1:doc0', b'f#1:/doc\0'):
    try:
        log.ack_identity(malformed)
    except ValueError:
        pass
    else:
        raise AssertionError('malformed open token accepted: %r' % malformed)
base = os.path.join(root, 'fresh-image')
for prefix in range(7):
    out = os.path.join(root, 'ack-copy-%d' % prefix)
    assert call('apply', trace, base, out, str(prefix)).returncode == 0
    with open(out, 'rb') as f:
        data = f.read()
    want = bytearray(64)
    if prefix >= 1: want[7:10] = b'abc'
    if prefix >= 2: want[20:25] = b'defgh'
    assert data == bytes(want), prefix
with open(trace, 'rb') as f:
    raw = f.read()
first_ack = 24 + 3 + 24 + 5 + 24
for suffix, mutation in [('zero', lambda b: b.__setitem__(slice(first_ack + 8, first_ack + 16), struct.pack('<q', 0))),
                         ('gap', lambda b: b.__setitem__(slice(first_ack + 8, first_ack + 16), struct.pack('<q', 3))),
                         ('length', lambda b: b.__setitem__(slice(first_ack + 16, first_ack + 24), struct.pack('<Q', 1))),
                         ('identity', lambda b: b.__setitem__(first_ack + 24, ord('x')))]:
    damaged = bytearray(raw)
    mutation(damaged)
    path = os.path.join(root, 'ack-bad-' + suffix)
    with open(path, 'wb') as f: f.write(damaged)
    assert call('summary', path).returncode != 0, suffix
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 10 - ordered ack markers parse, replay as no-ops, and reject malformed ordinals'; else echo 'not ok 10 - ordered ack markers parse, replay as no-ops, and reject malformed ordinals'; bad=1; fi
truncate -s 64 "$W/fork-image"
LINUXFS_RECORD_IMAGE="$W/fork-image" LINUXFS_RECORD_LOG="$W/fork-trace" LD_PRELOAD="$W/recorder.so" \
  "$W/fixture" "$W/fork-image" "$W/other" - fork > "$W/fork-out" 2>&1 || { cat "$W/fork-out"; exit 1; }
python3 -I - "$ROOT/tests/lib/crash-log.py" "$W/fork-trace" "$W/fork-image" <<'PY'
import json, subprocess, sys
summary = json.loads(subprocess.check_output([sys.executable, sys.argv[1], 'summary', sys.argv[2]]))
assert (summary['records'], summary['acks']) == (4, 0), summary
with open(sys.argv[3], 'rb') as f:
    assert f.read(1) == b'\0'
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 11 - a forked child cannot write the recorded image with an inherited trace'; else echo 'not ok 11 - a forked child cannot write the recorded image with an inherited trace'; bad=1; fi
truncate -s 64 "$W/early-fork-image"
LINUXFS_RECORD_IMAGE="$W/early-fork-image" LINUXFS_RECORD_LOG="$W/early-fork-trace" LD_PRELOAD="$W/recorder.so" \
  "$W/fixture" "$W/early-fork-image" "$W/other" "$W/early-fork-moved" fork-before-pin > "$W/early-fork-out" 2>&1 || { cat "$W/early-fork-out"; exit 1; }
python3 -I - "$W/early-fork-moved" "$W/early-fork-trace" <<'PY'
import os, sys
with open(sys.argv[1], 'rb') as f:
    assert f.read(1) == b'\0'
assert not os.path.exists(sys.argv[2])
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 12 - a child cannot write a renamed image fd before the first trace record'; else echo 'not ok 12 - a child cannot write a renamed image fd before the first trace record'; bad=1; fi
truncate -s 64 "$W/exec-image"
LINUXFS_RECORD_IMAGE="$W/exec-image" LINUXFS_RECORD_LOG="$W/exec-trace" LD_PRELOAD="$W/recorder.so" \
  "$W/fixture" "$W/exec-image" "$W/other" - fork-exec > "$W/exec-out" 2>&1
r=$?
if [ "$r" = 0 ]; then echo 'ok 13 - a forked and execed child cannot write the inherited image fd'; else echo 'not ok 13 - a forked and execed child cannot write the inherited image fd'; cat "$W/exec-out"; bad=1; fi
truncate -s 64 "$W/owner-exec-image"
LINUXFS_RECORD_IMAGE="$W/owner-exec-image" LINUXFS_RECORD_LOG="$W/owner-exec-trace" LD_PRELOAD="$W/recorder.so" \
  "$W/fixture" "$W/owner-exec-image" "$W/other" - owner-exec > "$W/owner-exec-out" 2>&1
r=$?
if [ "$r" = 125 ] && python3 -I - "$ROOT/tests/lib/crash-log.py" "$W/owner-exec-trace" "$W/owner-exec-image" <<'PY'
import json, subprocess, sys
summary = json.loads(subprocess.check_output([sys.executable, sys.argv[1], 'summary', sys.argv[2]]))
assert (summary['records'], summary['writes']) == (1, 1), summary
with open(sys.argv[3], 'rb') as f:
    assert f.read(1) == b'\0'
PY
then
  echo 'ok 14 - owner exec cannot alter image before reopening the existing trace fails'
else
  echo 'not ok 14 - owner exec cannot alter image before reopening the existing trace fails'
  cat "$W/owner-exec-out"
  bad=1
fi
python3 -I - "$ROOT/tests/lib/crash-log.py" "$ROOT/tests/lib/crash-prefix-ext4.py" "$W" <<'PY'
import importlib.util, os, struct, sys
def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module
log = load('crash_identity_log', sys.argv[1])
oracle = load('crash_identity_oracle', sys.argv[2])
root = sys.argv[3]
expected = (b'f#1:/doc0', b'd#2:/', b'd#3:/', b'f#1:/doc0',
            b'd#4:/sub', b'd#5:/', b'f#6:/doc0', b'd#7:/')
def make(path, identities):
    with open(path, 'wb') as stream:
        for kind, off, data in [(b'W', 0, b'x'), (b'F', 0, b''),
                                (b'A', 1, identities[0]), (b'A', 2, identities[1]),
                                (b'W', 1, b'y')] + [
                                    (b'A', ordinal, identities[ordinal - 1]) for ordinal in range(3, 9)]:
            stream.write(struct.pack('<4sB3xqQ', b'LFS1', ord(kind), off, len(data)))
            stream.write(data)
checks = [{'label': label, 'ack_ordinal': ordinal, 'files': {}}
          for label, ordinal in zip(('doc0 saved', 'sub created', 'doc0 renamed and saved', 'doc1 saved'),
                                    (2, 3, 6, 8))]
good = os.path.join(root, 'identity-good.trace')
make(good, expected)
assert [c['prefix'] for c in oracle.boundaries(log.records(good), checks, good)] == [4, 6, 9, 11]
shifted = list(expected)
shifted[2] = b'd#3:/unrelated'
bad = os.path.join(root, 'identity-shifted.trace')
make(bad, shifted)
try:
    oracle.boundaries(log.records(bad), checks, bad)
except ValueError:
    pass
else:
    raise AssertionError('eight ordered A records hid an unrelated callback')
for suffix, index, value in (('renamed-handle', 3, b'f#9:/doc0'),
                             ('new-file-reused-handle', 6, b'f#1:/doc0')):
    wrong = list(expected)
    wrong[index] = value
    path = os.path.join(root, 'identity-' + suffix + '.trace')
    make(path, wrong)
    try:
        oracle.boundaries(log.records(path), checks, path)
    except ValueError:
        pass
    else:
        raise AssertionError('wrong open-handle relationship accepted: ' + suffix)
reused = list(expected)
for index in (2, 4, 5, 7):
    reused[index] = b'd#2:' + reused[index].split(b':', 1)[1]
path = os.path.join(root, 'identity-reused-directories.trace')
make(path, reused)
try:
    oracle.boundaries(log.records(path), checks, path)
except ValueError:
    pass
else:
    raise AssertionError('separate directory opens reused one token')
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 15 - callback identity prevents ordinal replacement'; else echo 'not ok 15 - callback identity prevents ordinal replacement'; bad=1; fi
python3 -I - "$ROOT/tests/lib/crash-log.py" "$ROOT/tests/lib/crash-prefix-ext4.py" "$W" <<'PY'
import importlib.util, os, struct, sys
def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module
log = load('failed_cut_log', sys.argv[1])
oracle = load('failed_cut_oracle', sys.argv[2])
root = sys.argv[3]
fresh, trace, keep = [os.path.join(root, name) for name in ('failed-fresh.img', 'failed-trace', 'retained-cut')]
os.mkdir(keep)
with open(fresh, 'wb') as stream: stream.write(b'\0' * 16)
with open(trace, 'wb') as stream:
    stream.write(struct.pack('<4sB3xqQ', b'LFS1', ord('W'), 7, 3))
    stream.write(b'abc')
actual = oracle.check_one
def fault(image, scratch, prefix, checks):
    if prefix == 1: raise RuntimeError('planted failed cut')
oracle.check_one = fault
try:
    try:
        oracle.replay_prefixes(fresh, trace, log.records(trace), [], 1, keep)
    except RuntimeError as error:
        assert str(error) == 'planted failed cut', error
    else:
        raise AssertionError('planted failed cut passed')
finally:
    oracle.check_one = actual
with open(os.path.join(keep, 'failed-cut.img'), 'rb') as stream:
    cut = stream.read()
with open(os.path.join(keep, 'failed-prefix.txt')) as stream:
    prefix = stream.read()
assert cut == b'\0' * 7 + b'abc' + b'\0' * 6 and prefix == '1\n'
assert os.path.exists(fresh) and os.path.exists(trace)
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 16 - failed ext4 cut keeps its raw replay image and prefix'; else echo 'not ok 16 - failed ext4 cut keeps its raw replay image and prefix'; bad=1; fi
truncate -s 64 "$W/renamed-open-image"
LINUXFS_RECORD_IMAGE="$W/renamed-open-image" LINUXFS_RECORD_LOG="$W/renamed-open-trace" LD_PRELOAD="$W/recorder.so" \
  "$W/fixture" "$W/renamed-open-image" "$W/other" "$W/renamed-open-moved" rename-recreate-acks || exit 1
python3 -I - "$ROOT/tests/lib/crash-log.py" "$W/renamed-open-trace" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location('crash_log_rename', sys.argv[1])
log = importlib.util.module_from_spec(spec)
spec.loader.exec_module(log)
with open(sys.argv[2], 'rb') as stream:
    markers = []
    for kind, _, size, at in log.records(sys.argv[2]):
        if kind == b'A':
            stream.seek(at)
            markers.append(stream.read(size))
assert len(markers) == 2 and markers[0] != markers[1], markers
assert all(b'/doc0' in marker for marker in markers), markers
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 17 - rename and recreate keep distinct open-handle acknowledgments'; else echo 'not ok 17 - rename and recreate keep distinct open-handle acknowledgments'; bad=1; fi
python3 -I - "$ROOT/tests/lib/crash-prefix-ext4.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location('exact_markers', sys.argv[1])
oracle = importlib.util.module_from_spec(spec)
spec.loader.exec_module(oracle)
checks = [{'prefix': p, 'files': {'doc0': 'saved', 'doc1': 'second'}}
          for p in (3, 5, 8, 16)]
checks[0]['data_prefix'] = 1
checks[3]['data_prefix'] = 14
def bad(prefix, files, sub=False):
    try:
        oracle.require_saved(prefix, checks, lambda name: files.get(name), lambda name: sub)
    except RuntimeError:
        return
    raise AssertionError('impossible state accepted at exact marker %d: %r' % (prefix, files))
bad(1, {'doc0': 'wrong'})  # A1: fsynced file's surviving bytes
bad(0, {'doc0': 'partial'}, sub=True)  # before A1: sub not yet created
bad(2, {'doc0': 'wrong'})  # after A1, before A2: saved bytes remain
bad(2, {'doc0': 'saved', 'sub/doc0': 'saved'})  # before A2: no moved name
bad(3, {'doc0': 'saved'}, sub=True)  # A2: sub not yet created
bad(5, {'sub/doc0': 'saved'}, sub=True)  # A3: rename not yet called
bad(14, {'sub/doc0': 'saved', 'doc1': 'second'}, sub=True)  # A7: new rename not yet called
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 18 - exact fsync markers reject operations that have not happened'; else echo 'not ok 18 - exact fsync markers reject operations that have not happened'; bad=1; fi
python3 -I - "$ROOT/tests/lib/crash-prefix-fuse.py" "$ROOT/tests/lib/crash-prefix-ext4.py" <<'PY'
import hashlib, importlib.util, subprocess, sys, tempfile, types

def load(label, path):
    spec = importlib.util.spec_from_file_location(label, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

fuse = load('xfs_negative', sys.argv[1])
oracle = load('xfs_content', sys.argv[2])
saved = hashlib.sha256(b'original').hexdigest()
second = hashlib.sha256(b'second').hexdigest()
wrong = hashlib.sha256(b'damaged').hexdigest()
checks = [{'prefix': p, 'files': {'doc0': saved, 'doc1': second}}
          for p in (2, 3, 6, 8)]
checks[0]['data_prefix'] = 1
checks[3]['data_prefix'] = 7

class Process:
    def poll(self): return None
    def wait(self, timeout=None): return 0

fuse.subprocess = types.SimpleNamespace(Popen=lambda *a, **k: Process(),
    TimeoutExpired=subprocess.TimeoutExpired, STDOUT=subprocess.STDOUT)
fuse.mounted = lambda mount: True
fuse.attached = lambda mount: False
fuse.directory = lambda mount, name: name == 'sub'
checker_calls = []
def checker(args, timeout=30):
    checker_calls.append(args)
    return types.SimpleNamespace(returncode=0, stdout=b'clean')
fuse.command = checker

for label, names in (('missing', {'sub/doc0': saved}),
                     ('wrong bytes', {'sub/doc0': saved, 'doc1': wrong})):
    fuse.read_name = lambda mount, name, names=names: names.get(name)
    with tempfile.TemporaryDirectory(prefix='xfs-negative.') as scratch:
        try:
            fuse.remount('xfs', 'unused', 'unused', scratch, oracle, 8, checks)
        except RuntimeError as error:
            assert 'saved doc1 is absent or changed' in str(error), (label, error)
        else:
            raise AssertionError('%s acknowledged XFS file passed' % label)
    assert not checker_calls, 'data loss reached the checker without failing'

fuse.read_name = lambda mount, name: {'sub/doc0': saved, 'doc1': second}.get(name)
with tempfile.TemporaryDirectory(prefix='xfs-positive.') as scratch:
    fuse.remount('xfs', 'unused', 'unused', scratch, oracle, 8, checks)
assert len(checker_calls) == 1 and checker_calls[0][-2] == 'xfs', checker_calls
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 19 - XFS replay rejects missing and wrong acknowledged bytes'; else echo 'not ok 19 - XFS replay rejects missing and wrong acknowledged bytes'; bad=1; fi
python3 -I - "$ROOT/tests/lib/crash-prefix-fuse.py" "$ROOT/tests/lib/crash-prefix-ext4.py" <<'PY'
import hashlib, importlib.util, subprocess, sys, tempfile, types

def load(label, path):
    spec = importlib.util.spec_from_file_location(label, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

fuse = load('ntfs_negative', sys.argv[1])
oracle = load('ntfs_content', sys.argv[2])
saved = hashlib.sha256(b'original').hexdigest()
second = hashlib.sha256(b'second').hexdigest()
wrong = hashlib.sha256(b'damaged').hexdigest()
checks = [{'prefix': p, 'files': {'doc0': saved, 'doc1': second}}
          for p in (2, 3, 6, 8)]
checks[0]['data_prefix'] = 1
checks[3]['data_prefix'] = 7

class Process:
    def poll(self): return None
    def wait(self, timeout=None): return 0

mount_calls = []
def start(args, **kwargs):
    mount_calls.append(args)
    return Process()
fuse.subprocess = types.SimpleNamespace(Popen=start,
    TimeoutExpired=subprocess.TimeoutExpired, STDOUT=subprocess.STDOUT)
fuse.mounted = lambda mount: True
fuse.attached = lambda mount: False
fuse.directory = lambda mount, name: name == 'sub'
checker_calls = []
checker_code = [0]
def checker(args, timeout=30):
    checker_calls.append(args)
    return types.SimpleNamespace(returncode=checker_code[0], stdout=b'checker diagnostic')
fuse.command = checker

for label, names in (('missing', {'sub/doc0': saved}),
                     ('wrong bytes', {'sub/doc0': saved, 'doc1': wrong})):
    fuse.read_name = lambda mount, name, names=names: names.get(name)
    with tempfile.TemporaryDirectory(prefix='ntfs-negative.') as scratch:
        try:
            fuse.remount('ntfs', 'unused', 'unused', scratch, oracle, 8, checks)
        except RuntimeError as error:
            assert 'saved doc1 is absent or changed' in str(error), (label, error)
        else:
            raise AssertionError('%s acknowledged NTFS file passed' % label)
    assert not checker_calls, 'data loss reached the checker without failing'

assert mount_calls and all(call[call.index('-o') + 1] == 'type=ntfs3'
                           for call in mount_calls), mount_calls
fuse.read_name = lambda mount, name: {'sub/doc0': saved, 'doc1': second}.get(name)
with tempfile.TemporaryDirectory(prefix='ntfs-positive.') as scratch:
    fuse.remount('ntfs', 'unused', 'unused', scratch, oracle, 8, checks)
assert len(checker_calls) == 1 and checker_calls[0][-2] == 'ntfs', checker_calls
checker_code[0] = 1
with tempfile.TemporaryDirectory(prefix='ntfs-checker-negative.') as scratch:
    try:
        fuse.remount('ntfs', 'unused', 'unused', scratch, oracle, 8, checks)
    except RuntimeError as error:
        assert 'ntfs checker after remount' in str(error), error
    else:
        raise AssertionError('native NTFS checker failure passed')
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 20 - NTFS replay rejects lost bytes and native checker failure'; else echo 'not ok 20 - NTFS replay rejects lost bytes and native checker failure'; bad=1; fi
python3 -I - "$ROOT/tests/lib/crash-prefix-fuse.py" "$ROOT/tests/lib/crash-prefix-ext4.py" <<'PY'
import hashlib, importlib.util, subprocess, sys, tempfile, types

def load(label, path):
    spec = importlib.util.spec_from_file_location(label, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

fuse = load('exfat_negative', sys.argv[1])
oracle = load('exfat_content', sys.argv[2])
saved = hashlib.sha256(b'original').hexdigest()
second = hashlib.sha256(b'second').hexdigest()
wrong = hashlib.sha256(b'damaged').hexdigest()
checks = [{'prefix': p, 'files': {'doc0': saved, 'doc1': second}}
          for p in (2, 3, 6, 8)]
checks[0]['data_prefix'] = 1
checks[3]['data_prefix'] = 7

class Process:
    def poll(self): return None
    def wait(self, timeout=None): return 0

mount_calls = []
def start(args, **kwargs):
    mount_calls.append(args)
    return Process()
fuse.subprocess = types.SimpleNamespace(Popen=start,
    TimeoutExpired=subprocess.TimeoutExpired, STDOUT=subprocess.STDOUT)
fuse.mounted = lambda mount: True
fuse.attached = lambda mount: False
fuse.directory = lambda mount, name: name == 'sub'
checker_calls = []
checker_code = [0]
def checker(args, timeout=30):
    checker_calls.append(args)
    return types.SimpleNamespace(returncode=checker_code[0], stdout=b'checker diagnostic')
fuse.command = checker

for label, names in (('missing', {'sub/doc0': saved}),
                     ('wrong bytes', {'sub/doc0': saved, 'doc1': wrong})):
    fuse.read_name = lambda mount, name, names=names: names.get(name)
    before = len(checker_calls)
    with tempfile.TemporaryDirectory(prefix='exfat-negative.') as scratch:
        try:
            fuse.remount('exfat', 'unused', 'unused', scratch, oracle, 8, checks)
        except RuntimeError as error:
            assert 'saved doc1 is absent or changed' in str(error), (label, error)
        else:
            raise AssertionError('%s acknowledged exFAT file passed' % label)
    assert len(checker_calls) == before + 1, 'data loss reached the post-mount checker'

assert mount_calls and all(call[call.index('-o') + 1] == 'type=exfat'
                           for call in mount_calls), mount_calls
fuse.read_name = lambda mount, name: {'sub/doc0': saved, 'doc1': second}.get(name)
before = len(checker_calls)
with tempfile.TemporaryDirectory(prefix='exfat-positive.') as scratch:
    fuse.remount('exfat', 'unused', 'unused', scratch, oracle, 8, checks)
assert len(checker_calls) == before + 2 and all(call[-2] == 'exfat'
       for call in checker_calls), checker_calls

checker_code[0] = 1
before_mounts, before_checks = len(mount_calls), len(checker_calls)
with tempfile.TemporaryDirectory(prefix='exfat-checker-negative.') as scratch:
    try:
        fuse.remount('exfat', 'unused', 'unused', scratch, oracle, 8, checks)
    except RuntimeError as error:
        assert 'exfat checker before remount' in str(error), error
    else:
        raise AssertionError('native exFAT checker failure passed')
assert len(mount_calls) == before_mounts and len(checker_calls) == before_checks + 1
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 21 - exFAT replay rejects lost bytes and pre-mount checker failure'; else echo 'not ok 21 - exFAT replay rejects lost bytes and pre-mount checker failure'; bad=1; fi
python3 -I - "$ROOT/tests/lib/crash-prefix-fuse.py" "$ROOT/tests/lib/crash-prefix-ext4.py" <<'PY'
import hashlib, importlib.util, subprocess, sys, tempfile, types

def load(label, path):
    spec = importlib.util.spec_from_file_location(label, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

fuse = load('fat_negative', sys.argv[1])
oracle = load('fat_content', sys.argv[2])
saved = hashlib.sha256(b'original').hexdigest()
second = hashlib.sha256(b'second').hexdigest()
wrong = hashlib.sha256(b'damaged').hexdigest()
checks = [{'prefix': p, 'files': {'doc0': saved, 'doc1': second}}
          for p in (2, 3, 6, 8)]
checks[0]['data_prefix'] = 1
checks[3]['data_prefix'] = 7
dirty = ('fsck.fat 4.2 (2021-01-31)\n'
         'Dirty bit is set. Fs was not properly unmounted and some data may be corrupt.\n'
         ' Automatically removing dirty bit.\n\nLeaving filesystem unchanged.\n'
         '/cut.img: 0 files, 0/65399 clusters\n').encode('utf-8')

class Process:
    def poll(self): return None
    def wait(self, timeout=None): return 0

mount_calls = []
def start(args, **kwargs):
    mount_calls.append(args)
    return Process()
fuse.subprocess = types.SimpleNamespace(Popen=start,
    TimeoutExpired=subprocess.TimeoutExpired, STDOUT=subprocess.STDOUT)
fuse.mounted = lambda mount: True
fuse.attached = lambda mount: False
fuse.directory = lambda mount, name: name == 'sub'
checker_calls = []
checker_output = [dirty]
def checker(args, timeout=30):
    checker_calls.append(args)
    return types.SimpleNamespace(returncode=1, stdout=checker_output[0])
fuse.command = checker

for label, names in (('missing', {'sub/doc0': saved}),
                     ('wrong bytes', {'sub/doc0': saved, 'doc1': wrong})):
    fuse.read_name = lambda mount, name, names=names: names.get(name)
    before = len(checker_calls)
    with tempfile.TemporaryDirectory(prefix='fat-negative.') as scratch:
        try:
            fuse.remount('vfat', 'unused', 'unused', scratch, oracle, 8, checks)
        except RuntimeError as error:
            assert 'saved doc1 is absent or changed' in str(error), (label, error)
        else:
            raise AssertionError('%s acknowledged FAT file passed' % label)
    assert len(checker_calls) == before + 1, 'data loss reached the post-mount checker'

assert mount_calls and all(call[call.index('-o') + 1] == 'type=vfat'
                           for call in mount_calls), mount_calls
fuse.read_name = lambda mount, name: {'sub/doc0': saved, 'doc1': second}.get(name)
before = len(checker_calls)
with tempfile.TemporaryDirectory(prefix='fat-positive.') as scratch:
    fuse.remount('vfat', 'unused', 'unused', scratch, oracle, 8, checks)
assert len(checker_calls) == before + 2 and all(call[-2] == 'vfat'
       for call in checker_calls), checker_calls

checker_output[0] = dirty.replace(b'Leaving filesystem unchanged.',
    b'Contains a free cluster (3). Assuming EOF.\nLeaving filesystem unchanged.')
before_mounts, before_checks = len(mount_calls), len(checker_calls)
with tempfile.TemporaryDirectory(prefix='fat-checker-negative.') as scratch:
    try:
        fuse.remount('vfat', 'unused', 'unused', scratch, oracle, 8, checks)
    except RuntimeError as error:
        assert 'vfat checker before remount' in str(error), error
    else:
        raise AssertionError('native FAT structural diagnostic passed as dirty-only')
assert len(mount_calls) == before_mounts and len(checker_calls) == before_checks + 1
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 22 - FAT replay preserves bytes and allows only the dirty-bit checker result'; else echo 'not ok 22 - FAT replay preserves bytes and allows only the dirty-bit checker result'; bad=1; fi
python3 -I - "$ROOT/tests/lib/crash-prefix-fuse.py" "$ROOT/tests/lib/crash-prefix-ext4.py" <<'PY'
import hashlib, importlib.util, subprocess, sys, tempfile, types

def load(label, path):
    spec = importlib.util.spec_from_file_location(label, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

fuse = load('f2fs_negative', sys.argv[1])
oracle = load('f2fs_content', sys.argv[2])
saved = hashlib.sha256(b'original').hexdigest()
second = hashlib.sha256(b'second').hexdigest()
wrong = hashlib.sha256(b'damaged').hexdigest()
checks = [{'prefix': p, 'files': {'doc0': saved, 'doc1': second}}
          for p in (2, 3, 6, 8)]
checks[0]['data_prefix'] = 1
checks[3]['data_prefix'] = 7

class Process:
    def poll(self): return None
    def wait(self, timeout=None): return 0

mount_calls = []
def start(args, **kwargs):
    mount_calls.append(args)
    return Process()
fuse.subprocess = types.SimpleNamespace(Popen=start,
    TimeoutExpired=subprocess.TimeoutExpired, STDOUT=subprocess.STDOUT)
fuse.mounted = lambda mount: True
fuse.attached = lambda mount: False
fuse.directory = lambda mount, name: name == 'sub'
checker_calls = []
checker_code = [0]
def checker(args, timeout=30):
    checker_calls.append(args)
    return types.SimpleNamespace(returncode=checker_code[0], stdout=b'checker diagnostic')
fuse.command = checker

for label, names in (('missing', {'sub/doc0': saved}),
                     ('wrong bytes', {'sub/doc0': saved, 'doc1': wrong})):
    fuse.read_name = lambda mount, name, names=names: names.get(name)
    before = len(checker_calls)
    with tempfile.TemporaryDirectory(prefix='f2fs-negative.') as scratch:
        try:
            fuse.remount('f2fs', 'unused', 'unused', scratch, oracle, 8, checks)
        except RuntimeError as error:
            assert 'saved doc1 is absent or changed' in str(error), (label, error)
        else:
            raise AssertionError('%s acknowledged F2FS file passed' % label)
    assert len(checker_calls) == before, 'data loss reached the post-mount checker'

assert mount_calls and all(call[call.index('-o') + 1] == 'type=f2fs'
                           for call in mount_calls), mount_calls
fuse.read_name = lambda mount, name: {'sub/doc0': saved, 'doc1': second}.get(name)
before = len(checker_calls)
with tempfile.TemporaryDirectory(prefix='f2fs-positive.') as scratch:
    fuse.remount('f2fs', 'unused', 'unused', scratch, oracle, 8, checks)
assert len(checker_calls) == before + 1 and checker_calls[-1][-2] == 'f2fs', checker_calls

checker_code[0] = 1
with tempfile.TemporaryDirectory(prefix='f2fs-checker-negative.') as scratch:
    try:
        fuse.remount('f2fs', 'unused', 'unused', scratch, oracle, 8, checks)
    except RuntimeError as error:
        assert 'f2fs checker after remount' in str(error), error
    else:
        raise AssertionError('native F2FS checker failure passed')
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 23 - F2FS replay rejects acknowledged data loss and checker failure'; else echo 'not ok 23 - F2FS replay rejects acknowledged data loss and checker failure'; bad=1; fi
python3 -I - "$ROOT/tests/lib/crash-prefix-fuse.py" "$ROOT/tests/lib/crash-prefix-ext4.py" <<'PY'
import hashlib, importlib.util, subprocess, sys, tempfile, types

def load(label, path):
    spec = importlib.util.spec_from_file_location(label, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

fuse = load('btrfs_negative', sys.argv[1])
oracle = load('btrfs_content', sys.argv[2])
saved = hashlib.sha256(b'original').hexdigest()
second = hashlib.sha256(b'second').hexdigest()
wrong = hashlib.sha256(b'damaged').hexdigest()
checks = [{'prefix': p, 'files': {'doc0': saved, 'doc1': second}}
          for p in (2, 3, 6, 8)]
checks[0]['data_prefix'] = 1
checks[3]['data_prefix'] = 7

class Process:
    def poll(self): return None
    def wait(self, timeout=None): return 0

mount_calls = []
def start(args, **kwargs):
    mount_calls.append(args)
    return Process()
fuse.subprocess = types.SimpleNamespace(Popen=start,
    TimeoutExpired=subprocess.TimeoutExpired, STDOUT=subprocess.STDOUT)
fuse.mounted = lambda mount: True
fuse.attached = lambda mount: False
fuse.directory = lambda mount, name: name == 'sub'
checker_calls = []
checker_code = [0]
def checker(args, timeout=30):
    checker_calls.append(args)
    return types.SimpleNamespace(returncode=checker_code[0], stdout=b'checker diagnostic')
fuse.command = checker

for label, names in (('missing', {'sub/doc0': saved}),
                     ('wrong bytes', {'sub/doc0': saved, 'doc1': wrong})):
    fuse.read_name = lambda mount, name, names=names: names.get(name)
    before = len(checker_calls)
    with tempfile.TemporaryDirectory(prefix='btrfs-negative.') as scratch:
        try:
            fuse.remount('btrfs', 'unused', 'unused', scratch, oracle, 8, checks)
        except RuntimeError as error:
            assert 'saved doc1 is absent or changed' in str(error), (label, error)
        else:
            raise AssertionError('%s acknowledged Btrfs file passed' % label)
    assert len(checker_calls) == before, 'data loss reached the post-mount checker'

assert mount_calls and all(call[call.index('-o') + 1] == 'type=btrfs'
                           for call in mount_calls), mount_calls
fuse.read_name = lambda mount, name: {'sub/doc0': saved, 'doc1': second}.get(name)
before = len(checker_calls)
with tempfile.TemporaryDirectory(prefix='btrfs-positive.') as scratch:
    fuse.remount('btrfs', 'unused', 'unused', scratch, oracle, 8, checks)
assert len(checker_calls) == before + 1 and checker_calls[-1][-2] == 'btrfs', checker_calls

checker_code[0] = 1
with tempfile.TemporaryDirectory(prefix='btrfs-checker-negative.') as scratch:
    try:
        fuse.remount('btrfs', 'unused', 'unused', scratch, oracle, 8, checks)
    except RuntimeError as error:
        assert 'btrfs checker after remount' in str(error), error
    else:
        raise AssertionError('native Btrfs checker failure passed')
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 24 - Btrfs replay rejects acknowledged data loss and checker failure'; else echo 'not ok 24 - Btrfs replay rejects acknowledged data loss and checker failure'; bad=1; fi
python3 -I - "$ROOT/tests/lib/crash-log.py" "$W" <<'PY'
import importlib.util, os, struct, sys
spec = importlib.util.spec_from_file_location('ack_flush', sys.argv[1])
log = importlib.util.module_from_spec(spec)
spec.loader.exec_module(log)
root = sys.argv[2]

def trace(name, events):
    path = os.path.join(root, name)
    with open(path, 'wb') as output:
        for kind, offset, data in events:
            output.write(struct.pack('<4sB3xqQ', b'LFS1', ord(kind), offset, len(data)))
            output.write(data)
    return path

good = trace('acked-flush-good.trace',
             [(b'W', 0, b'x'), (b'D', 0, b''),
              (b'A', 1, b'f#1:/doc0'), (b'A', 2, b'd#2:/')])
log.require_sequential_ack_flushes(log.records(good))
bad = trace('acked-flush-bad.trace',
            [(b'W', 0, b'x'), (b'D', 0, b''), (b'A', 1, b'f#1:/doc0'),
             (b'W', 1, b'y'), (b'A', 2, b'd#2:/'), (b'D', 0, b'')])
try:
    log.require_sequential_ack_flushes(log.records(bad))
except ValueError as error:
    assert 'acknowledgment 2' in str(error), error
else:
    raise AssertionError('an acknowledged write without a preceding block flush passed')
PY
r=$?
if [ "$r" = 0 ]; then echo 'ok 25 - an acknowledged sequential write needs a preceding block flush'; else echo 'not ok 25 - an acknowledged sequential write needs a preceding block flush'; bad=1; fi
echo '1..25'
exit "$bad"
