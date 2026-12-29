#!/bin/sh
# platform: macOS-only -- runs the 10.9 mkfs.xfs on a regular file (its device admission needs root; tests/erase-mavericks.sh has the
#           disks) and makes its system calls fail with tests/lib/io-fault.c, inside its own process. Nothing is attached or detached
#   usage: xfs-format-test.sh
#          LINUXFS_XFS_TEST_MKFS names a built mkfs.xfs; without it build/build-formatters.sh builds one, with everything else it builds.
#          Needs docker (build/linux-host.sh), for the build and for Linux's xfs_repair
set -u
[ "$(uname -s)" = Darwin ] || { echo 'xfs-format-test: macOS only' >&2; exit 77; }
ROOT=$(cd "$(dirname "$0")/.." && pwd)
# platform: build/linux-host.sh -- a Mac's docker sees only /Users, so the image is there
mkdir -p "$HOME/Library/Caches/mm-build"
D=$(mktemp -d "$HOME/Library/Caches/mm-build/xfs-format-test.XXXXXX") || exit 1
trap 'rm -rf "$D"' EXIT
n=0 failed=0
ok() { n=$((n + 1)); if [ "$1" = 0 ]; then echo "ok $n - $2"; else echo "not ok $n - $2"; failed=1; fi; }
MKFS=${LINUXFS_XFS_TEST_MKFS:-}
if [ -z "$MKFS" ]; then
  sh "$ROOT/build/linux-host.sh" sh "$ROOT/build/build-formatters.sh" "$D/built" > "$D/build.log" 2>&1 || { tail -n 20 "$D/build.log"; exit 1; }
  MKFS=$D/built/mkfs.xfs
fi
. "$ROOT/build/msc.sh"
CL=$(sh "$SHIPYARD_SCRIPTS/fetch_clang22.sh" "$ROOT/components/clang22" 2>/dev/null) || exit 1
SDK=$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh" 2>/dev/null) || exit 1
"$CL/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$SDK" -Wall -Werror -fuse-ld=lld -dynamiclib -o "$D/io-fault.dylib" "$ROOT/tests/lib/io-fault.c" || exit 1
# spec: tests/lib/linux-side.sh check -- the image is alone in its directory
mkdir "$D/img"; IMG=$D/img/xfs.img

# spec: packaging/newfs-linuxfs -- its own mkfs.xfs command, taken from it, on IMG
sed -n '/"\$here\/mkfs.xfs"/,/;;/p' "$ROOT/packaging/newfs-linuxfs" | tr -d '\\\n' | tr -s ' ' | sed 's/.*"$here\/mkfs.xfs" *//; s/ -L .*//' > "$D/options"
grep -q '^-f -K -m crc=1' "$D/options" || { echo "cannot read the options from packaging/newfs-linuxfs: $(cat "$D/options")"; exit 1; }
size() { perl -e 'open(F, ">>", $ARGV[0]) && truncate(F, $ARGV[1]) or die "$!\n"' "$IMG" "$1" || exit 1; }
format() { "$MKFS" $(cat "$D/options") -L "${1:-LABEL}" "$IMG" > "$D/out" 2>&1; }
said() { tail -n 2 "$D/out" | tr '\n' ' '; }

size 314572800
format 'Café ü1234'; rc=$?
ok $rc "300 MiB formats with a 12-byte UTF-8 label (rc $rc: $(said))"
if [ $rc = 0 ]; then
  sh "$ROOT/tests/lib/linux-side.sh" check xfs-format "$D/img" || failed=1
fi
format 0123456789abc; rc=$?
[ $rc = 1 ]; ok $? "a 13-byte label is refused (rc $rc: $(head -n 1 "$D/out"))"
rm -rf "$D/second"; ln -s "$IMG" "$D/link"
"$MKFS" $(cat "$D/options") -L LINK "$D/link" > "$D/out" 2>&1; rc=$?
[ $rc != 0 ]; ok $? "a symbolic link is not followed to its target (rc $rc: $(said))"

# spec: build/xfs/xfs-darwin.c io_stop -- each read, flush and cache flush, a sample of the writes and the last one, one failed at a time: never exit 0, and the message says why
fault() { # OP SKIP [ERRNO]: format with the OP after SKIP others failing with ERRNO (EIO); log in $D/iof.log
  : > "$D/iof.log"
  ( DYLD_INSERT_LIBRARIES=$D/io-fault.dylib IOF_FILE=$IMG IOF_OP=$1 IOF_OFF=0 IOF_LEN=999999999999 IOF_COUNT=1 IOF_SKIP=$2 IOF_LOG=$D/iof.log IOF_ERRNO=${3:-5}
    export DYLD_INSERT_LIBRARIES IOF_FILE IOF_OP IOF_OFF IOF_LEN IOF_COUNT IOF_SKIP IOF_LOG IOF_ERRNO; format )
}
for op in read write fsync ioctl; do
  hits=0 wrong= k=0
  while [ $k -lt 10000 ]; do
    fault $op $k; rc=$?
    grep -q '^failed' "$D/iof.log" || break
    hits=$((hits + 1)); [ $rc = 1 ] && grep -q 'the disk has read or write errors' "$D/out" || wrong="$wrong $k:$rc"
    [ "$(sed -n '/^failed/,$p' "$D/iof.log" | grep -c '^write')" = 0 ] || wrong="$wrong $k:wrote-on"
    case $op in write) k=$((k + 1 + k / 8)) ;; *) k=$((k + 1)) ;; esac
  done
  case $op in write) of="a sample of the writes" ;; *) of="every $op" ;; esac
  [ $hits -gt 0 ] && [ -z "$wrong" ]; ok $? "$of, one failed at a time: exit 1, says so, writes nothing more ($hits runs; call:exit wrong:$wrong)"
done
fault none 0; rc=$?
writes=$(grep -c '^write' "$D/iof.log")
[ $rc = 0 ] && [ "$writes" -gt 0 ]; ok $? "with the same library and no fault it formats (rc $rc, $writes writes)"
fault write $((writes - 1)); rc=$?
[ $rc = 1 ] && [ "$(grep -c '^failed write' "$D/iof.log")" = 1 ] && [ "$(grep -c '^write' "$D/iof.log")" = $((writes - 1)) ] &&
  grep -q 'the disk has read or write errors' "$D/out"; ok $? "the last write failed: exit 1, says so (rc $rc: $(said))"
fault write $writes; rc=$?
[ $rc = 0 ] && ! grep -q '^failed' "$D/iof.log"; ok $? "and there is no write after it (rc $rc)"
# spec: tools/media-darwin.c media_darwin_flush -- 45 is ENOTSUP and 102 EOPNOTSUPP on 10.9 (sys/errno.h): a disk may answer them, a file may not
for e in 45 102; do
  fault ioctl 0 $e; rc=$?
  [ $rc = 1 ] && grep -q 'the disk has read or write errors' "$D/out"; ok $? "a regular file's cache flush failing with errno $e fails the format (rc $rc: $(said))"
done
fault ioctl 0 25; rc=$?
[ $rc = 0 ] && grep -q '^failed ioctl' "$D/iof.log"; ok $? "and with ENOTTY, a regular file's own answer, does not (rc $rc)"

# spec: build/xfs/xfs-darwin.c xfs_darwin_topology -- too small is refused before the writer opens: on a disk that open clears old signatures
rm -f "$IMG"; size 313524224
printf 'an old volume' | dd of="$IMG" conv=notrunc 2> /dev/null; before=$(md5 -q "$IMG")
fault none 0; rc=$?
[ $rc = 1 ] && grep -q '^linuxfs formatter: XFS needs at least 300 MiB; this is 299 MiB$' "$D/out"; ok $? "299 MiB is refused (rc $rc: $(said))"
[ "$(md5 -q "$IMG")" = "$before" ] && ! grep -q '^open rw\|^write' "$D/iof.log"; ok $? "and is never opened for writing, nor written ($(tr '\n' ' ' < "$D/iof.log"))"
echo "1..$n"
exit $failed
