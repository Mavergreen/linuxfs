#!/bin/sh
# platform: host-agnostic -- E3 diagnostic runs with Linux FUSE in the build container
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LKLFUSE=${LKLFUSE:-/work/gate0-linux/out/lklfuse}
[ "$(uname -s)" = Linux ] && [ -c /dev/fuse ] || exit 77
[ -x "$LKLFUSE" ] || { echo "fault-mounted-linux.sh: missing $LKLFUSE" >&2; exit 2; }
BASE=${FAULT_TMP_ROOT:-/work/tmp}
W=$(mktemp -d "$BASE/fault-mounted.XXXXXX") || exit 1
M=$(mktemp -d "$BASE/fault-mounted-mnt.XXXXXX") || exit 1
pid=
mounted() { grep -q " $M " /proc/mounts; }
cleanup() {
  rc=$?
  if mounted; then fusermount3 -u "$M" 2>/dev/null || fusermount3 -uz "$M" 2>/dev/null || :; fi
  if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; fi
  if mounted; then
    echo "fault-mounted-linux.sh: still mounted at $M; evidence at $W" >&2
    exit 1
  fi
  rmdir "$M" 2>/dev/null || :
  if [ "$rc" -eq 0 ]; then rm -rf "$W"; else echo "fault-mounted-linux.sh: evidence at $W" >&2; fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
${CC:-cc} -std=gnu99 -Wall -Wextra -Werror -fPIC -shared -o "$W/fault.so" "$ROOT/tests/lib/fault-shim.c" -ldl -pthread || exit 1
truncate -s 64M "$W/ext4.img" || exit 1
mkfs.ext4 -q -F "$W/ext4.img" || exit 1
LINUXFS_FAULT_IMAGE="$W/ext4.img" LINUXFS_FAULT_LOG="$W/fault.log" \
  LINUXFS_FAULT_OP=read LINUXFS_FAULT_N=1 LINUXFS_FAULT_ACTION=eio \
  LD_PRELOAD="$W/fault.so" "$LKLFUSE" -f -o type=ext4 "$W/ext4.img" "$M" > "$W/daemon.log" 2>&1 &
pid=$!
i=0
while [ "$i" -lt 100 ]; do
  if mounted; then fusermount3 -u "$M" || exit 1; fi
  state=$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ')
  case $state in ''|Z*) break ;; esac
  sleep 0.1
  i=$((i + 1))
done
[ "$i" -lt 100 ] || { echo 'fault-mounted-linux.sh: daemon did not finish after unmount' >&2; exit 1; }
wait "$pid"
daemon_rc=$?
pid=
[ "$daemon_rc" -lt 125 ] || { echo "fault-mounted-linux.sh: daemon ended abnormally ($daemon_rc)" >&2; exit 1; }
echo "# daemon exit $daemon_rc"
if [ ! -f "$W/fault.log" ]; then
  cat "$W/daemon.log" >&2
  echo 'not ok 1 - daemon did not reach a disk read' >&2
  exit 1
fi
python3 -I "$ROOT/tests/lib/fault-log.py" verify "$W/fault.log" read 1 eio EIO || exit 1
echo 'ok 1 - real lklfuse selected its first disk read for fault injection'
echo '1..1'
