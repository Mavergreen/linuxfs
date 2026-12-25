#!/bin/sh
# platform: host-agnostic -- on the Linux host (build/linux-host.sh), building lklfuse's LKL if need be
#   usage: apfs-label-linux.sh
#          Renames an APFS volume through linux-apfs-rw's FS_IOC_SETFSLABEL
#          (components/linux-apfs/patches/0002-fs-ioc-fslabel.patch), as lklfuse's setvolname does on the Mac:
#          on a mkapfs image, mounted readwrite, the new name (a Unicode one, and one of 255 bytes) reads back
#          through FS_IOC_GETFSLABEL on a later mount and passes apfsck; a mount without readwrite, or read-only,
#          refuses it with EROFS and keeps the old name. Skips (77) off Linux. Builds LKL (build/build-lkl-linux.sh,
#          into the directory of LKLFUSE, default /work/gate0-linux/out/lklfuse) when it is missing.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LKLFUSE=${LKLFUSE:-/work/gate0-linux/out/lklfuse}
OUT=$(dirname "$LKLFUSE")
[ "$(uname -s)" = Linux ] || { echo "apfs-label-linux.sh: Linux host only" >&2; exit 77; }
# spec: tests/apfs-fixtures-linux.sh -- a host-agnostic test that skips fails (run-repo-tests.sh), so build LKL here when it is missing
if [ ! -f "$OUT/build/liblkl.a" ]; then
  sh "$ROOT/build/build-lkl-linux.sh" "$OUT" > "${TMPDIR:-/tmp}/apfs-label-build.log" 2>&1 &&
    [ -f "$OUT/build/liblkl.a" ] || { echo "apfs-label-linux.sh: building LKL failed:" >&2; tail -20 "${TMPDIR:-/tmp}/apfs-label-build.log" >&2; exit 1; }
fi
W=$(mktemp -d /tmp/apfs-label.XXXXXX)
trap 'rm -rf "$W"' EXIT
cc -O2 -g -Wall -I"$OUT/build/include" -I"$OUT/src/tools/lkl/include" -o "$W/apfs-label" \
  "$ROOT/tests/apfs-label.c" "$OUT/build/liblkl.a" -lpthread -lrt || exit 1
n=0 bad=0
ok() { n=$((n + 1)); if [ "$1" = 0 ]; then echo "ok $n - $2"; else echo "not ok $n - $2"; bad=1; fi; }
img=$W/apfs.img
truncate -s 64M "$img" && mkapfs -L linuxfs "$img" > /dev/null || exit 1
# platform: LKL prints its kernel log to stdout too
said() { "$W/apfs-label" "$img" "$@" 2> "$W/err" | grep -E "^(set|get|label) " | tr "\n" "|"; }
fsck_ok() { apfsck "$img" > "$W/fsck" 2>&1 && return 0; sed "s/^/# apfsck: /" "$W/fsck"; return 1; }
long=$(printf '%255s' '' | tr ' ' a)

got=$(said plain); [ "$got" = "label linuxfs|" ]; ok $? "FS_IOC_GETFSLABEL reads mkapfs's name (got: $got)"
got=$(said readwrite "Renamed é"); [ "$got" = "set 0|label Renamed é|" ]; ok $? "FS_IOC_SETFSLABEL renames the volume mounted readwrite (got: $got $(cat "$W/err"))"
fsck_ok; ok $? "and apfsck finds it clean"
got=$(said plain); [ "$got" = "label Renamed é|" ]; ok $? "the new name is the volume's on the next mount (got: $got)"
got=$(said plain Nope); [ "$got" = "set 30|label Renamed é|" ]; ok $? "a mount without readwrite refuses a rename with EROFS (30) and keeps the name (got: $got)"
got=$(said ro Nope); [ "$got" = "set 30|label Renamed é|" ]; ok $? "so does a read-only mount (got: $got)"
got=$(said readwrite "$long"); [ "$got" = "set 0|label $long|" ]; ok $? "a 255-byte name, APFS's longest, is taken (got: $(echo "$got" | cut -c1-40)...)"
fsck_ok; ok $? "and apfsck finds that clean too"
echo "1..$n"; exit $bad
