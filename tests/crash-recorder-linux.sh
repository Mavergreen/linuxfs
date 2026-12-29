#!/bin/sh
# platform: host-agnostic -- on Linux FUSE, prove E1 records the real daemon's disk writes and flushes
#   CRASH_EVIDENCE_ROOT must be a writable directory kept outside a disposable test container.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LKLFUSE=${LKLFUSE:-/work/gate0-linux/out/lklfuse}
FS=${CRASH_FS:-ext4}
[ "$(uname -s)" = Linux ] && [ -c /dev/fuse ] || exit 77
[ -x "$LKLFUSE" ] || { echo "crash-recorder-linux.sh: missing $LKLFUSE" >&2; exit 1; }
case $FS in ext4|btrfs|xfs|f2fs|ntfs|exfat|vfat|apfs) ;; *) echo "crash-recorder-linux.sh: unknown $FS" >&2; exit 2 ;; esac
. "$ROOT/tests/lib/fuse-answers.sh"
case ${CRASH_EVIDENCE_ROOT:-} in /*) ;; *) echo 'crash-recorder-linux.sh: CRASH_EVIDENCE_ROOT must be an absolute persistent directory' >&2; exit 2 ;; esac
[ -d "$CRASH_EVIDENCE_ROOT" ] && [ -w "$CRASH_EVIDENCE_ROOT" ] || { echo 'crash-recorder-linux.sh: CRASH_EVIDENCE_ROOT is not writable' >&2; exit 2; }
W=$(mktemp -d "$CRASH_EVIDENCE_ROOT/crash-recorder.XXXXXX") || exit 1
M=$(mktemp -d /tmp/crash-recorder-mnt.XXXXXX) || { rmdir "$W"; exit 1; }
chmod 755 "$M"
pid=
mounted() { grep -q " $M " /proc/mounts; }
wait_daemon() {
  i=0
  while [ "$i" -lt 300 ]; do
    state=$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ')
    case $state in ''|Z*) wait "$pid"; return $? ;; esac
    sleep 0.1
    i=$((i + 1))
  done
  echo 'crash-recorder-linux.sh: daemon did not exit after unmount' >&2
  return 124
}
flush_count() {
  [ -f "$W/trace" ] || { echo 0; return 0; }
  i=0
  while [ "$i" -lt 50 ]; do
    if result=$(python3 -I "$ROOT/tests/lib/crash-log.py" summary "$W/trace" 2> "$W/summary.err"); then
      printf '%s\n' "$result" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["flushes"])'
      return $?
    fi
    sleep 0.1
    i=$((i + 1))
  done
  cat "$W/summary.err" >&2
  return 1
}
cleanup() {
  failed=$1
  if mounted; then fusermount3 -u "$M" 2>/dev/null || fusermount3 -uz "$M" 2>/dev/null || :; fi
  if [ -n "$pid" ]; then
    kill "$pid" 2>/dev/null || :
    sleep 1
    kill -9 "$pid" 2>/dev/null || :
    wait "$pid" 2>/dev/null || :
  fi
  if mounted; then fusermount3 -uz "$M" 2>/dev/null || :; fi
  i=0
  while mounted && [ "$i" -lt 20 ]; do sleep 0.1; i=$((i + 1)); done
  if mounted; then
    echo "crash-recorder-linux.sh: still mounted at $M; preserved $W and $M" >&2
    return 1
  fi
  rmdir "$M" || return 1
  if [ "$failed" -ne 0 ]; then
    if [ "$FS" = ext4 ] && [ -f "$W/fresh.img" ] && [ -f "$W/trace" ] && [ -f "$W/checkpoints.json" ]; then
      cp "$ROOT/tests/lib/crash-prefix-ext4.py" "$ROOT/tests/lib/crash-log.py" "$W/" || return 1
      cat > "$W/replay.sh" <<'EOF'
#!/bin/sh
set -eu
D=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
python3 -I "$D/crash-prefix-ext4.py" "$D/fresh.img" "$D/trace" "$D/checkpoints.json" "$@"
EOF
      chmod +x "$W/replay.sh" || return 1
      echo "REPLAY: sh $W/replay.sh"
    fi
    echo "EVIDENCE: $W"
  else
    rm -r "$W"
  fi
}
trap 'exit 1' HUP INT TERM
trap 'rc=$?; cleanup "$rc" || rc=1; exit "$rc"' EXIT
${CC:-cc} -std=gnu99 -Wall -Wextra -Werror -fPIC -shared -o "$W/recorder.so" \
  "$ROOT/tests/lib/record-shim.c" -ldl -pthread || exit 1
size=128M; case $FS in xfs) size=320M ;; btrfs|apfs) size=256M ;; esac
truncate -s "$size" "$W/live.img" || exit 1
case $FS in
  ext4) mkfs.ext4 -q -F "$W/live.img" ;;
  btrfs|xfs) "mkfs.$FS" -q -f "$W/live.img" ;;
  f2fs) mkfs.f2fs -q "$W/live.img" ;;
  ntfs) mkntfs -q -F -Q "$W/live.img" ;;
  exfat|vfat) "mkfs.$FS" "$W/live.img" ;;
  apfs) mkapfs "$W/live.img" ;;
esac > "$W/mkfs.log" 2>&1 || { cat "$W/mkfs.log"; exit 1; }
cp "$W/live.img" "$W/fresh.img" || exit 1
type=$FS; [ "$FS" != ntfs ] || type=ntfs3
opts=; [ "$FS" != apfs ] || opts=,opts=readwrite
LINUXFS_RECORD_IMAGE="$W/live.img" LINUXFS_RECORD_LOG="$W/trace" \
  LD_PRELOAD="$W/recorder.so" "$LKLFUSE" -f -o "type=$type$opts" "$W/live.img" "$M" > "$W/daemon.log" 2>&1 &
pid=$!
fuse_up "$M" "$pid" || { cat "$W/daemon.log"; exit 1; }
before=$(flush_count) || exit 1
python3 -I "$ROOT/tests/lib/crash-workload.py" "$M" "$W/trace" "$W/checkpoints.json" 17 || exit 1
python3 -I - "$W/checkpoints.json" "$W/trace" <<'PY' || exit 1
import json, sys
with open(sys.argv[1]) as f:
    checks = json.load(f)['checkpoints']
ordinals = [c['ack_ordinal'] for c in checks]
if ordinals != [2, 3, 6, 8]:
    raise SystemExit('invalid crash workload acknowledgments: %r' % ordinals)
PY
after=$(flush_count) || exit 1
echo "# before fsync: $before flush records; after file and directory fsync: $after"
[ "$after" -gt "$before" ] || { echo 'not ok 1 - a completed fsync emitted no disk flush'; exit 1; }
fusermount3 -u "$M" || exit 1
wait_daemon || { cat "$W/daemon.log"; exit 1; }
pid=
python3 -I "$ROOT/tests/lib/crash-log.py" check-ack-flush "$W/trace" || exit 1
python3 -I - "$ROOT/tests/lib/crash-log.py" "$W/trace" <<'PY' || exit 1
import json, subprocess, sys
summary = json.loads(subprocess.check_output([sys.executable, sys.argv[1], 'summary', sys.argv[2]]))
print('# real daemon trace: %s' % summary)
if summary['writes'] < 1 or summary['flushes'] < 1:
    raise SystemExit('real daemon write or flush was not recorded')
PY
echo 'ok 1 - real daemon writes and flushes are recorded'
count=$(python3 -I "$ROOT/tests/lib/crash-log.py" summary "$W/trace" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["records"])') || exit 1
python3 -I "$ROOT/tests/lib/crash-log.py" apply "$W/trace" "$W/fresh.img" "$W/replayed.img" "$count" || exit 1
cmp "$W/live.img" "$W/replayed.img" || exit 1
echo 'ok 2 - replaying every record reconstructs the actual disk image'
if [ "$FS" = ext4 ]; then driver="$ROOT/tests/lib/crash-prefix-ext4.py"; else driver="$ROOT/tests/lib/crash-prefix-fuse.py"; fi
if [ -n "${CRASH_PREFIX_COUNT:-}" ]; then
  if [ "$FS" = ext4 ]; then
    TMPDIR="$W" CRASH_CUT_KEEP="$W" python3 -I "$driver" "$W/fresh.img" "$W/trace" "$W/checkpoints.json" --limit "$CRASH_PREFIX_COUNT" || exit 1
  else
    TMPDIR="$W" python3 -I "$driver" "$FS" "$W/fresh.img" "$W/trace" "$W/checkpoints.json" "$LKLFUSE" --limit "$CRASH_PREFIX_COUNT" || exit 1
  fi
  echo "ok 3 - focused $FS crash prefixes pass the content and checker oracle"
else
  if [ "$FS" = ext4 ]; then
    TMPDIR="$W" CRASH_CUT_KEEP="$W" python3 -I "$driver" "$W/fresh.img" "$W/trace" "$W/checkpoints.json" || exit 1
  else
    TMPDIR="$W" python3 -I "$driver" "$FS" "$W/fresh.img" "$W/trace" "$W/checkpoints.json" "$LKLFUSE" || exit 1
  fi
  echo 'ok 3 - every recorded crash prefix passes the content and checker oracle'
fi
echo '1..3'
