#!/bin/sh
# platform: Linux -- the E1 write recorder must log exact successful writes and flushes on the selected image alone
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
W=$(mktemp -d "${TMPDIR:-/tmp}/record-shim-test.XXXXXX") || exit 1
trap 'rm -rf "${W:?}"' EXIT
CC=${CC:-cc}
"$CC" -std=gnu99 -Wall -Wextra -Werror -fPIC -shared -o "$W/recorder.so" "$ROOT/tests/lib/record-shim.c" -ldl -pthread || exit 1
"$CC" -std=gnu99 -Wall -Wextra -Werror -o "$W/fixture" "$ROOT/tests/lib/record-shim-test.c" || exit 1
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
echo '1..5'
exit "$bad"
