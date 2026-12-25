#!/bin/sh
# platform: host-agnostic -- on the Linux host (build/linux-host.sh), building lklfuse's LKL if need be
#   usage: apfs-finderinfo-linux.sh
#          Writes and removes com.apple.FinderInfo, as the Mac's Finder does, on an APFS volume's root and on a file
#          through linux-apfs-rw (components/linux-apfs/patches/0003-finder-info-flag.patch): on a mkapfs image,
#          mounted readwrite, apfsck finds each step clean, so the inode's Finder-info flag follows the xattr.
#          Skips (77) off Linux. Builds LKL (build/build-lkl-linux.sh, into the directory of LKLFUSE, default
#          /work/gate0-linux/out/lklfuse) when it is missing.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LKLFUSE=${LKLFUSE:-/work/gate0-linux/out/lklfuse}
OUT=$(dirname "$LKLFUSE")
[ "$(uname -s)" = Linux ] || { echo "apfs-finderinfo-linux.sh: Linux host only" >&2; exit 77; }
# spec: tests/apfs-fixtures-linux.sh -- a host-agnostic test that skips fails (run-repo-tests.sh), so build LKL here when it is missing
if [ ! -f "$OUT/build/liblkl.a" ]; then
  sh "$ROOT/build/build-lkl-linux.sh" "$OUT" > "${TMPDIR:-/tmp}/apfs-finderinfo-build.log" 2>&1 &&
    [ -f "$OUT/build/liblkl.a" ] || { echo "apfs-finderinfo-linux.sh: building LKL failed:" >&2; tail -20 "${TMPDIR:-/tmp}/apfs-finderinfo-build.log" >&2; exit 1; }
fi
W=$(mktemp -d /tmp/apfs-finderinfo.XXXXXX)
trap 'rm -rf "$W"' EXIT
cc -O2 -g -Wall -I"$OUT/build/include" -I"$OUT/src/tools/lkl/include" -o "$W/apfs-finderinfo" \
  "$ROOT/tests/apfs-finderinfo.c" "$OUT/build/liblkl.a" -lpthread -lrt || exit 1
n=0 bad=0
ok() { n=$((n + 1)); if [ "$1" = 0 ]; then echo "ok $n - $2"; else echo "not ok $n - $2"; bad=1; fi; }
img=$W/apfs.img
truncate -s 64M "$img" && mkapfs -L linuxfs "$img" > /dev/null || exit 1
# platform: LKL prints its kernel log to stdout too
said() { "$W/apfs-finderinfo" "$img" "$1" 2> "$W/err" | grep -E "^(root|file) " | tr "\n" "|"; }
fsck_ok() { apfsck "$img" > "$W/fsck" 2>&1 && return 0; sed "s/^/# apfsck: /" "$W/fsck"; return 1; }

got=$(said set); [ "$got" = "root 0|file 0|" ]; ok $? "com.apple.FinderInfo is written on the root and on a file (got: $got $(cat "$W/err"))"
fsck_ok; ok $? "and apfsck finds the Finder-info flags right"
got=$(said set); [ "$got" = "root 0|file 0|" ]; ok $? "and written again over itself (got: $got $(cat "$W/err"))"
fsck_ok; ok $? "and apfsck still finds them right"
got=$(said remove); [ "$got" = "root 0|file 0|" ]; ok $? "com.apple.FinderInfo is removed from both (got: $got $(cat "$W/err"))"
fsck_ok; ok $? "and apfsck finds the flags cleared"
echo "1..$n"; exit $bad
