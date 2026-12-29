#!/bin/sh
# platform: host-agnostic -- Linux build container only; needs mkntfs, mkapfs, GCC ASan and UBSan
#   usage: hostile-probe-linux.sh
#          Bounded E4 probe slice: trace actual reads of fresh NTFS/APFS images,
#          mutate those bytes, and replay committed hostile probe images.
set -u
[ "$(uname -s)" = Linux ] || { echo 'hostile-probe-linux.sh: Linux only' >&2; exit 77; }
ROOT=$(cd "$(dirname "$0")/.." && pwd)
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
python3 -I "$ROOT/tests/lib/hostile-probe.py" "$W/probe" "$W" "$W" "$ROOT/tests/corpus/hostile"
r=$?
[ "$r" = 0 ] && good=1
exit "$r"
