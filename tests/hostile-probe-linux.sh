#!/bin/sh
# platform: host-agnostic -- Linux build container only; needs the eight mkfs tools, GCC ASan and UBSan
#   usage: hostile-probe-linux.sh
#          Bounded E4 probe slice: trace actual reads of fresh images from all eight root parsers,
#          mutate those bytes, and replay committed hostile probe images.
set -u
[ "$(uname -s)" = Linux ] || { echo 'hostile-probe-linux.sh: Linux only' >&2; exit 77; }
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PYTHONDONTWRITEBYTECODE=1 python3 -I - "$ROOT/tests/lib/hostile-probe.py" <<'PY' || exit 1
import runpy
import sys
parsers = runpy.run_path(sys.argv[1])['ROOT_PARSERS']
assert parsers == ('ext4', 'btrfs', 'xfs', 'ntfs', 'f2fs', 'exfat', 'vfat', 'apfs')
PY
W=$(mktemp -d "${TMPDIR:-/tmp}/hostile-probe.XXXXXX") || exit 1
good=0
finish() {
  if [ "$good" = 1 ]; then rm -rf "${W:?}"; else echo "# hostile-probe: retained $W"; fi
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
python3 -I "$ROOT/tests/lib/hostile-probe.py" "$W/probe" "$W" "$W" "$ROOT/tests/corpus/hostile"
r=$?
[ "$r" = 0 ] && good=1
exit "$r"
