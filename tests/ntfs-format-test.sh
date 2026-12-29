#!/bin/sh
# platform: macOS-only -- runs the 10.9 mkntfs on a regular file (its device admission needs root; tests/erase-mavericks.sh has the
#           disks) and makes its system calls fail with tests/lib/io-fault.c, inside its own process. Nothing is attached or detached
#   usage: ntfs-format-test.sh
#          LINUXFS_NTFS_TEST_MKNTFS names a built mkntfs; without it build/build-formatters.sh builds one, with everything else it builds.
#          Needs docker (build/linux-host.sh), for the build and for Linux's ntfsfix
set -u
[ "$(uname -s)" = Darwin ] || { echo 'ntfs-format-test: macOS only' >&2; exit 77; }
ROOT=$(cd "$(dirname "$0")/.." && pwd)
# platform: build/linux-host.sh -- a Mac's docker sees only /Users, so the image is there
mkdir -p "$HOME/Library/Caches/mm-build"
D=$(mktemp -d "$HOME/Library/Caches/mm-build/ntfs-format-test.XXXXXX") || exit 1
trap 'rm -rf "$D"' EXIT
n=0 failed=0
ok() { n=$((n + 1)); if [ "$1" = 0 ]; then echo "ok $n - $2"; else echo "not ok $n - $2"; failed=1; fi; }
MKNTFS=${LINUXFS_NTFS_TEST_MKNTFS:-}
if [ -z "$MKNTFS" ]; then
  sh "$ROOT/build/linux-host.sh" sh "$ROOT/build/build-formatters.sh" "$D/built" > "$D/build.log" 2>&1 || { tail -n 20 "$D/build.log"; exit 1; }
  MKNTFS=$D/built/mkntfs
fi
. "$ROOT/build/msc.sh"
CL=$(sh "$SHIPYARD_SCRIPTS/fetch_clang22.sh" "$ROOT/components/clang22" 2>/dev/null) || exit 1
SDK=$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh" 2>/dev/null) || exit 1
"$CL/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$SDK" -Wall -Werror -fuse-ld=lld -dynamiclib -o "$D/io-fault.dylib" "$ROOT/tests/lib/io-fault.c" || exit 1
# spec: tests/lib/linux-side.sh check -- the image is alone in its directory
mkdir "$D/img"; IMG=$D/img/ntfs.img
said() { tail -n 2 "$D/out" | tr '\n' ' '; }

# spec: packaging/newfs-linuxfs -- mkntfs -Q -L LABEL, and -F because this is a file
fault() { # OP SKIP SECTOR [SECTORS]: format a blank image of SECTOR-byte sectors (claiming SECTORS of them) with the OP after SKIP others failing with EIO; log in $D/iof.log
  : > "$D/iof.log"
  rm -f "$IMG"; perl -e 'open(F, ">", $ARGV[0]) && truncate(F, 16777216) or die "$!\n"' "$IMG" || exit 1
  ( DYLD_INSERT_LIBRARIES=$D/io-fault.dylib IOF_FILE=$IMG IOF_OP=$1 IOF_OFF=0 IOF_LEN=9000000000000000000 IOF_COUNT=1 IOF_SKIP=$2 IOF_LOG=$D/iof.log IOF_BLOCK=$3
    export DYLD_INSERT_LIBRARIES IOF_FILE IOF_OP IOF_OFF IOF_LEN IOF_COUNT IOF_SKIP IOF_LOG IOF_BLOCK
    "$MKNTFS" -F -s "$3" -Q -L 'Café' "$IMG" ${4:-} > "$D/out" 2>&1 )
}

# spec: patches/formatters/ntfs-3g-media-guard.patch linuxfs_format_write -- a raw node takes whole sectors only
for sector in 512 4096; do
  fault none 0 $sector; rc=$?
  ok $rc "$sector-byte sectors: 16 MiB formats (rc $rc: $(said))"
  odd=$(awk -v s=$sector '/^write/ && ($2 % s || $3 % s)' "$D/iof.log" | wc -l | tr -d ' ')
  writes=$(grep -c '^write' "$D/iof.log")
  [ "$writes" -gt 0 ] && [ "$odd" = 0 ]; ok $? "$sector-byte sectors: every write is of whole sectors ($odd of $writes are not)"
  sh "$ROOT/tests/lib/linux-side.sh" check ntfs-format-$sector "$D/img" || failed=1
done

# spec: ntfsprogs/mkntfs.c mkntfs_initialize_rl_logfile -- from 12 GiB up the log is 64 MiB, and $Bitmap is 32 MiB for each TiB, written twice. On the raw
#       node every write waits for the disk, so both go out 1 MiB at a time. The file is 16 MiB: the library swallows what is written
for size in 12884905984:12GiB:64:200 1099511631872:1TiB:128:240; do
  IFS=: read -r bytes what mib most <<ROW
$size
ROW
  IOF_SWALLOW=1; export IOF_SWALLOW
  fault none 0 512 $((bytes / 512)); rc=$?
  unset IOF_SWALLOW
  sum=$(awk -v end="$bytes" '/^write/ { n++; b += $3; if ($2 + $3 > end) past++; if ($2 + $3 == end) last++ } END { printf "%d %d %d %d", n, b / 1048576, past, last }' "$D/iof.log")
  set -- $sum
  [ $rc = 0 ] && [ "$1" -gt 0 ] && [ "$1" -le "$most" ] && [ "$2" -ge "$mib" ]; ok $? "$what: at least $mib MiB goes out in at most $most writes (rc $rc: $2 MiB in $1 writes)"
  [ "$3" = 0 ] && [ "$4" = 1 ]; ok $? "$what: the backup boot sector ends the volume and nothing is written past it ($3 past, $4 at the end)"
done

# spec: patches/formatters/ntfs-3g-media-guard.patch linuxfs_io -- each read, write, flush, cache flush and close, one failed at a time:
#       never exit 0, and the message says why
for op in read write fsync ioctl close; do
  hits=0 wrong= k=0
  while [ $k -lt 10000 ]; do
    fault $op $k 512; rc=$?
    grep -q '^failed' "$D/iof.log" || break
    hits=$((hits + 1)); [ $rc = 1 ] && grep -q '^linuxfs formatter: the disk has read or write errors' "$D/out" || wrong="$wrong $k:$rc"
    [ "$(sed -n '/^failed/,$p' "$D/iof.log" | grep -c '^write')" = 0 ] || wrong="$wrong $k:wrote-on"
    k=$((k + 1))
  done
  [ $hits -gt 0 ] && [ -z "$wrong" ]; ok $? "every $op, one failed at a time: exit 1, says so, writes nothing more ($hits runs; call:exit wrong:$(echo "$wrong" | cut -c1-200))"
done
echo "1..$n"
exit $failed
