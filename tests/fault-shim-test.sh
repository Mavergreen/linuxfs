#!/bin/sh
# platform: host-agnostic -- the E3 Linux preload fixture runs in the build container
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
CC=${CC:-cc}
T=$(mktemp -d "${TMPDIR:-/tmp}/fault-shim-test.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT HUP INT TERM
"$CC" -std=gnu99 -Wall -Wextra -Werror -fPIC -shared -o "$T/fault.so" "$ROOT/tests/lib/fault-shim.c" -ldl -pthread
"$CC" -std=gnu99 -Wall -Wextra -Werror -o "$T/fixture" "$ROOT/tests/lib/fault-shim-fixture.c" -pthread
dd if=/dev/zero of="$T/image" bs=1 count=64 2>/dev/null
dd if=/dev/zero of="$T/other" bs=1 count=64 2>/dev/null

case_run() {
  label=$1 op=$2 nth=$3 action=$4 expected=$5
  fixture_op=${6:-$op}
  dd if=/dev/zero of="$T/image" bs=1 count=64 2>/dev/null
  : > "$T/other"
  dd if=/dev/zero of="$T/other" bs=1 count=64 2>/dev/null
  LINUXFS_FAULT_IMAGE="$T/image" LINUXFS_FAULT_LOG="$T/$label.log" \
    LINUXFS_FAULT_OP="$op" LINUXFS_FAULT_N="$nth" LINUXFS_FAULT_ACTION="$action" \
    LD_PRELOAD="$T/fault.so" "$T/fixture" "$fixture_op" "$T/image" "$T/other" > "$T/$label.out"
  diff -u "$T/$label.want" "$T/$label.out"
  python3 "$ROOT/tests/lib/fault-log.py" verify "$T/$label.log" "$op" "$nth" "$action" "$expected"
}

printf '4 0\n-1 5\n' > "$T/read.want"
case_run read read 2 eio EIO
echo 'ok 1 - the second image read fails with EIO; another file is excluded'

printf '2 0\n4 0\n' > "$T/short.want"
case_run short write 1 short SHORT
python3 - "$T/image" <<'PY'
import sys
with open(sys.argv[1], 'rb') as f:
    f.seek(8)
    assert f.read(4) == b'ab\0\0', 'the later write hid the first short prefix'
    f.seek(16)
    assert f.read(4) == b'abcd'
PY
echo 'ok 2 - a short write writes only its returned prefix and a later write completes'

printf '4 0\n-1 28\n' > "$T/no-space.want"
case_run no-space write 2 enospc ENOSPC
echo 'ok 3 - the second image write fails with ENOSPC'

printf '%s\n' '-1 5' '0 0' > "$T/flush.want"
case_run flush flush 1 eio EIO
echo 'ok 4 - the first image flush fails with EIO'

if python3 "$ROOT/tests/lib/fault-log.py" verify "$T/read.log" read 3 eio EIO > "$T/bad.out" 2>&1; then
  echo 'not ok 5 - an unreached ordinal is rejected'; exit 1
fi
echo 'ok 5 - an unreached ordinal is rejected'

printf '4 0\n-1 5\n' > "$T/readv.want"
case_run readv read 2 eio EIO readv
echo 'ok 6 - vectored reads share the read ordinal'

printf '2 0\n4 0\n' > "$T/writev.want"
case_run writev write 1 short SHORT writev
python3 - "$T/image" <<'PY'
import sys
with open(sys.argv[1], 'rb') as f:
    f.seek(8)
    assert f.read(4) == b'ab\0\0', 'the later vectored write hid the first short prefix'
    f.seek(16)
    assert f.read(4) == b'abcd'
PY
echo 'ok 7 - a vectored short write returns and writes its prefix'

printf '0 0\n-1 28\n' > "$T/datasync.want"
case_run datasync flush 2 enospc ENOSPC datasync
echo 'ok 8 - data sync shares the flush ordinal'

printf 'old log\n' > "$T/existing.log"
set +e
LINUXFS_FAULT_IMAGE="$T/image" LINUXFS_FAULT_LOG="$T/existing.log" \
  LINUXFS_FAULT_OP=write LINUXFS_FAULT_N=1 LINUXFS_FAULT_ACTION=eio \
  LD_PRELOAD="$T/fault.so" "$T/fixture" write "$T/image" "$T/other" > "$T/existing.out" 2> "$T/existing.err"
rc=$?
set -e
[ "$rc" -eq 125 ] && [ "$(cat "$T/existing.log")" = 'old log' ] &&
  grep -q 'cannot open exclusive fault log' "$T/existing.err" || {
    echo 'not ok 9 - an existing log makes the target fail closed'; exit 1;
  }
echo 'ok 9 - an existing log makes the target fail closed'

LINUXFS_FAULT_IMAGE="$T/image" LINUXFS_FAULT_LOG="$T/fork.log" \
  LINUXFS_FAULT_OP=write LINUXFS_FAULT_N=1 LINUXFS_FAULT_ACTION=eio \
  LD_PRELOAD="$T/fault.so" "$T/fixture" fork-write "$T/image" "$T/other" > "$T/fork.out" 2> "$T/fork.err"
[ ! -e "$T/fork.log" ] && grep -q 'target call in a forked child' "$T/fork.err" || {
  echo 'not ok 10 - a forked child cannot consume the parent ordinal'; exit 1;
}
echo 'ok 10 - a forked child cannot consume the parent ordinal'

set +e
LINUXFS_FAULT_IMAGE="$T/image" LINUXFS_FAULT_LOG="$T/image" \
  LINUXFS_FAULT_OP=write LINUXFS_FAULT_N=1 LINUXFS_FAULT_ACTION=eio \
  LD_PRELOAD="$T/fault.so" "$T/fixture" write "$T/image" "$T/other" > "$T/same.out" 2> "$T/same.err"
rc=$?
set -e
[ "$rc" -eq 125 ] && grep -q 'log is the image' "$T/same.err" || {
  echo 'not ok 11 - the image cannot also be the fault log'; exit 1;
}
echo 'ok 11 - the image cannot also be the fault log'

LINUXFS_FAULT_IMAGE="$T/image" LINUXFS_FAULT_LOG="$T/threads.log" \
  LINUXFS_FAULT_OP=read LINUXFS_FAULT_N=1 LINUXFS_FAULT_ACTION=eio \
  LD_PRELOAD="$T/fault.so" "$T/fixture" threads-read "$T/image" "$T/other" > "$T/threads.out"
grep -qx 'one of eight reads failed with EIO' "$T/threads.out"
python3 "$ROOT/tests/lib/fault-log.py" verify "$T/threads.log" read 1 eio EIO
[ "$(wc -l < "$T/threads.log")" -eq 8 ]
echo 'ok 12 - concurrent first use gives eight ordered calls and one injection'

LINUXFS_FAULT_IMAGE="$T/image" LINUXFS_FAULT_LOG="$T/armed.log" \
  LINUXFS_FAULT_OP=write LINUXFS_FAULT_N=1 LINUXFS_FAULT_ACTION=eio \
  LINUXFS_FAULT_ARM="$T/arm" LD_PRELOAD="$T/fault.so" \
  "$T/fixture" armed-write "$T/image" "$T/other" > "$T/armed.out"
printf '%s\n' '-1 5' > "$T/armed.want"
diff -u "$T/armed.want" "$T/armed.out"
python3 "$ROOT/tests/lib/fault-log.py" verify "$T/armed.log" write 1 eio EIO
echo 'ok 13 - calls before arming do not consume the first workload ordinal'

LINUXFS_FAULT_IMAGE="$T/image" LINUXFS_FAULT_LOG="$T/detail-fault.log" \
  LINUXFS_FAULT_DETAIL_LOG="$T/detail.log" LINUXFS_FAULT_OP=read \
  LINUXFS_FAULT_N=1 LINUXFS_FAULT_ACTION=eio LD_PRELOAD="$T/fault.so" \
  "$T/fixture" read "$T/image" "$T/other" > "$T/detail.out"
printf '%s\n' '-1 5' '4 0' > "$T/detail.want"
diff -u "$T/detail.want" "$T/detail.out"
printf '%s\n' '1 read 0 4 -1 5' '2 read 0 4 4 0' > "$T/detail-lines.want"
diff -u "$T/detail-lines.want" "$T/detail.log"
python3 "$ROOT/tests/lib/fault-log.py" verify "$T/detail-fault.log" read 1 eio EIO
echo 'ok 14 - read detail records the failed span and its successful retry'
for control in sticky poison; do
  LINUXFS_FAULT_IMAGE="$T/image" LINUXFS_FAULT_LOG="$T/control-$control-fault.log" \
    LINUXFS_FAULT_DETAIL_LOG="$T/control-$control-detail.log" \
    LINUXFS_FAULT_OP=read LINUXFS_FAULT_N=1 LINUXFS_FAULT_ACTION=eio \
    LINUXFS_FAULT_READ_CONTROL="$control" LD_PRELOAD="$T/fault.so" \
    "$T/fixture" read-control "$T/image" "$T/other" > "$T/control-$control.out"
done
printf '%s\n' '-1 5 -1' '-1 5 -1' > "$T/control-sticky.want"
printf '%s\n' '-1 5 -1' '4 0 165' > "$T/control-poison.want"
diff -u "$T/control-sticky.want" "$T/control-sticky.out"
diff -u "$T/control-poison.want" "$T/control-poison.out"
grep -qx '2 read CONTROL_EIO' "$T/control-sticky-fault.log"
grep -qx '2 read CONTROL_POISON' "$T/control-poison-fault.log"
for control in sticky poison; do
  python3 "$ROOT/tests/lib/fault-log.py" verify-control "$T/control-$control-fault.log" \
    "$T/control-$control-detail.log" 1 "$control"
done
echo 'ok 15 - sticky and poison controls alter a retry of the same image span'
echo '1..15'
