#!/bin/sh
# platform: host-agnostic -- Linux FUSE build container only
#   usage: hostile-mount-linux.sh
#          Bounded E4 native mount slice: mutate traced probe-read bytes of
#          fresh NTFS/APFS images, then read-only mount and list through lklfuse.
set -u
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
python3 -I "$ROOT/tests/lib/hostile-mount.py" "$LKLFUSE" "$W/probe" "$W" "$W"
r=$?
[ "$r" = 0 ] && good=1
exit "$r"
