#!/bin/sh
# platform: host-agnostic -- on the Linux host (build/linux-host.sh), building lklfuse's LKL if need be
#   usage: apfs-xattr-flags-linux.sh
#          The xattrs whose presence an APFS inode's internal flags record (apfsprogs apfsck/inode.c:48-58, 107-112,
#          778-779): com.apple.FinderInfo, com.apple.ResourceFork and com.apple.system.Security, written, written
#          again and removed through linux-apfs-rw (components/linux-apfs/patches/0003-xattr-inode-flags.patch) on
#          an APFS volume's root and on a file. On a mkapfs image mounted
#          readwrite, apfsck finds every step clean. A root with Finder info in an xfield (the other place apfsck
#          accepts it; tests/apfs-finder-xfield.c) keeps its flag when the xattr goes. Skips (77) off Linux. Builds LKL
#          (build/build-lkl-linux.sh, into the directory of LKLFUSE, default /work/gate0-linux/out/lklfuse) when it
#          is missing.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LKLFUSE=${LKLFUSE:-/work/gate0-linux/out/lklfuse}
OUT=$(dirname "$LKLFUSE")
[ "$(uname -s)" = Linux ] || { echo "apfs-xattr-flags-linux.sh: Linux host only" >&2; exit 77; }
# spec: tests/apfs-fixtures-linux.sh -- a host-agnostic test that skips fails (run-repo-tests.sh), so build LKL here when it is missing
if [ ! -f "$OUT/build/liblkl.a" ]; then
  sh "$ROOT/build/build-lkl-linux.sh" "$OUT" > "${TMPDIR:-/tmp}/apfs-xattr-flags-build.log" 2>&1 &&
    [ -f "$OUT/build/liblkl.a" ] || { echo "apfs-xattr-flags-linux.sh: building LKL failed:" >&2; tail -20 "${TMPDIR:-/tmp}/apfs-xattr-flags-build.log" >&2; exit 1; }
fi
W=$(mktemp -d /tmp/apfs-xattr-flags.XXXXXX)
trap 'rm -rf "$W"' EXIT
cc -O2 -g -Wall -I"$OUT/build/include" -I"$OUT/src/tools/lkl/include" -o "$W/apfs-xattr" \
  "$ROOT/tests/apfs-xattr.c" "$OUT/build/liblkl.a" -lpthread -lrt || exit 1
cc -O2 -Wall -o "$W/apfs-finder-xfield" "$ROOT/tests/apfs-finder-xfield.c" || exit 1
n=0 bad=0
ok() { n=$((n + 1)); if [ "$1" = 0 ]; then echo "ok $n - $2"; else echo "not ok $n - $2"; bad=1; fi; }
img=$W/apfs.img
fresh() { rm -f "$img"; truncate -s 64M "$img" && mkapfs -L linuxfs "$img" > /dev/null || exit 1; }
# platform: LKL prints its kernel log to stdout too
said() { "$W/apfs-xattr" "$img" "$@" 2> "$W/err" | grep -E "^(root|file) " | tr "\n" "|"; }
fsck_ok() { apfsck "$img" > "$W/fsck" 2>&1 && return 0; sed "s/^/# apfsck: /" "$W/fsck"; return 1; }
had() { echo "root 0 $1|file 0 $1|"; }

for x in com.apple.FinderInfo:32:32 com.apple.ResourceFork:100:5000 com.apple.system.Security:64:64; do
  name=${x%%:*} rest=${x#*:}; size=${rest%%:*} again=${rest#*:}
  fresh
  got=$(said set "$name" "$size"); [ "$got" = "$(had "$size")" ]; ok $? "$name ($size bytes) is written on the root and on a file, and reads back (got: $got $(cat "$W/err"))"
  fsck_ok; ok $? "and apfsck finds the inodes' flags right"
  got=$(said set "$name" "$again"); [ "$got" = "$(had "$again")" ]; ok $? "and written again ($again bytes) over itself (got: $got $(cat "$W/err"))"
  fsck_ok; ok $? "and apfsck still finds them right"
  got=$(said remove "$name"); [ "$got" = "$(had -)" ]; ok $? "$name is removed from both, and is gone (got: $got $(cat "$W/err"))"
  fsck_ok; ok $? "and apfsck finds the flags cleared"
done

fresh
"$W/apfs-finder-xfield" "$img" > "$W/xf" 2>&1; ok $? "the root gets Finder info in an xfield ($(cat "$W/xf"))"
fsck_ok; ok $? "and apfsck finds that image clean"
got=$(said set com.apple.FinderInfo 32); [ "$got" = "$(had 32)" ]; ok $? "com.apple.FinderInfo is written as an xattr too (got: $got $(cat "$W/err"))"
got=$(said remove com.apple.FinderInfo); [ "$got" = "$(had -)" ]; ok $? "and removed (got: $got $(cat "$W/err"))"
fsck_ok; ok $? "and the root keeps its Finder-info flag for the xfield: apfsck finds it clean"
echo "1..$n"; exit $bad
