#!/bin/sh
# platform: host-agnostic -- Linux FUSE build container only
#   usage: hostile-mount-linux.sh [--gate-seconds N]
#          Bounded E4 native mount slice: mutate traced probe-read bytes of
#          fresh images of all eight root parsers, then read-only mount and list through lklfuse.
set -u
[ "$#" -eq 0 ] || { [ "$#" -eq 2 ] && [ "$1" = --gate-seconds ]; } || exit 2
[ "$(uname -s)" = Linux ] || { echo 'hostile-mount-linux.sh: Linux only' >&2; exit 77; }
[ -c /dev/fuse ] || { echo 'hostile-mount-linux.sh: /dev/fuse missing' >&2; exit 77; }
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LKLFUSE=${LKLFUSE:-/work/gate0-linux/out/lklfuse}
[ -x "$LKLFUSE" ] || { echo "hostile-mount-linux.sh: no $LKLFUSE" >&2; exit 1; }
PYTHONDONTWRITEBYTECODE=1 python3 -I "$ROOT/tests/lib/hostile-mount-test.py" || exit 1
W=$(mktemp -d "${TMPDIR:-/tmp}/hostile-mount.XXXXXX") || exit 1
chmod 755 "$W"
good=0
finish() {
  if [ "$good" = 1 ]; then rm -rf "${W:?}"; else echo "# hostile-mount: retained $W"; fi
}
trap finish EXIT
cc -O1 -g -Wall -Wextra -Werror -fsanitize=address,undefined -fno-omit-frame-pointer \
  -include "$ROOT/tests/lib/probe-readtrace.h" \
  -o "$W/probe" "$ROOT/tools/probe.c" "$ROOT/tools/fsrules.c" || exit 1
truncate -s 64M "$W/ntfs.img"
mkntfs -q -F -Q -L Windows "$W/ntfs.img" > "$W/mkntfs.log" 2>&1 || exit 1
truncate -s 64M "$W/apfs.img"
mkapfs -L 'Time Machine' "$W/apfs.img" > "$W/mkapfs.log" 2>&1 || exit 1
for fs in ext4 btrfs f2fs; do truncate -s 128M "$W/$fs.img" || exit 1; done
truncate -s 320M "$W/xfs.img" || exit 1
for fs in exfat vfat; do truncate -s 64M "$W/$fs.img" || exit 1; done
mkfs.ext4 -q -F "$W/ext4.img" > "$W/mkfs-ext4.log" 2>&1 || exit 1
mkfs.btrfs -q -f "$W/btrfs.img" > "$W/mkfs-btrfs.log" 2>&1 || exit 1
mkfs.xfs -q -f "$W/xfs.img" > "$W/mkfs-xfs.log" 2>&1 || exit 1
mkfs.f2fs -q -f "$W/f2fs.img" > "$W/mkfs-f2fs.log" 2>&1 || exit 1
mkfs.exfat -L CARD "$W/exfat.img" > "$W/mkfs-exfat.log" 2>&1 || exit 1
mkfs.vfat -F 32 "$W/vfat.img" > "$W/mkfs-vfat.log" 2>&1 || exit 1
python3 -I "$ROOT/tests/lib/hostile-mount.py" "$LKLFUSE" "$W/probe" "$W" "$W" "$@"
r=$?
if [ "$r" -eq 0 ] && [ "$#" -eq 2 ]; then
  python3 -I - "$ROOT/tests/lib/hostile-mount.py" "$W/gate-summary.json" "$2" <<'PY'
import json
import runpy
import sys
gate = runpy.run_path(sys.argv[1])['gate_summary_ok']
with open(sys.argv[2]) as stream:
    rows = json.load(stream)
if not gate(rows, int(sys.argv[3])):
    raise SystemExit('hostile-mount: missing timed gate counts or duration')
print('# timed gate summary verified: 8 filesystems')
PY
  r=$?
fi
[ "$r" = 0 ] && good=1
exit "$r"
