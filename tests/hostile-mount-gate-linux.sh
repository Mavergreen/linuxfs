#!/bin/sh
# platform: host-agnostic -- Linux FUSE build container only
#   usage: hostile-mount-gate-linux.sh
#          E4 item 15: 60 minutes of traced-byte mounted mutations per filesystem.
#          HOSTILE_MOUNT_GATE_SECONDS < 3600 requires HOSTILE_MOUNT_GATE_DIAGNOSTIC=1;
#          a shortened diagnostic is not release gate acceptance.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
seconds=${HOSTILE_MOUNT_GATE_SECONDS:-3600}
case $seconds in ''|*[!0-9]*) echo 'hostile-mount-gate: invalid duration' >&2; exit 2 ;; esac
[ "$seconds" -gt 0 ] || { echo 'hostile-mount-gate: duration must be positive' >&2; exit 2; }
if [ "$seconds" -lt 3600 ]; then
  [ "${HOSTILE_MOUNT_GATE_DIAGNOSTIC:-}" = 1 ] || {
    echo 'hostile-mount-gate: shorter than 3600 seconds requires diagnostic mode' >&2
    exit 1
  }
  echo "# shortened E4 diagnostic: $seconds seconds per filesystem; not gate acceptance"
fi
exec sh "$ROOT/tests/hostile-mount-linux.sh" --gate-seconds "$seconds"
