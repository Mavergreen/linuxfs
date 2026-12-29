#!/bin/sh
# platform: macOS-only -- tools/media-darwin.c reads IOKit's media and takes the kernel's exclusive lock on a raw disk
#   usage: media-darwin-test.sh
#          Which disk a formatter may write (tools/media-darwin.c), on small attached images of its own, never mounted:
#          a partition of a sound GPT disk is admitted, and only once; one that overlaps its sibling, or the
#          partition map itself, is refused, each for its own reason; and a formatter's regular file is made, never followed to
#          through a link, never a device. No byte of a disk is written.
#          Admission reads the startup disk's extent, which takes root: sudo -n in a guest nobody keeps (LINUXFS_DISPOSABLE_GUEST=1), and
#          anywhere else those checks are skipped, saying so.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/build/msc.sh"
CL=$(sh "$SHIPYARD_SCRIPTS/fetch_clang22.sh" "$ROOT/components/clang22" 2>/dev/null) || exit 1
SDK=$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh" 2>/dev/null) || exit 1
D=$(mktemp -d "${TMPDIR:-/tmp}/media-darwin-test.XXXXXX") || exit 1
devs=
cleanup() { for d in $devs; do hdiutil detach -quiet "$d"; done; rm -rf "${D:?}"; }
trap cleanup EXIT
n=0 bad=0
ok() { n=$((n + 1)); if [ "$1" = 0 ]; then echo "ok $n - $2"; else echo "not ok $n - $2"; bad=1; fi; }
for t in media-darwin-file-test.c media-darwin-probe.c media-guard-probe.c; do
  case $t in media-darwin-probe.c) md= ;; *) md=$ROOT/tools/media-darwin.c ;; esac
  "$CL/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$SDK" -fuse-ld=lld -std=c99 -Wall -Wextra -Werror -I"$ROOT/tools" -o "$D/${t%.c}" \
    "$ROOT/tests/$t" "$ROOT/tools/media.c" "$ROOT/tools/media-gpt.c" ${md:+"$md"} "$ROOT/tools/wipe.c" -framework IOKit -framework CoreFoundation || exit 1
done
mkdir "$D/files"
"$D/media-darwin-file-test" "$D/files" > "$D/out" 2>&1; rc=$?
ok $rc "a formatter's regular file: made, cut short, never through a link, never a device (exit $rc: $(tail -n 1 "$D/out"))"

# spec: tests/lib/gpt-wrap.py -- gpt IMAGE FIRST-LAST...: the same for the 10.9 python: a 4 MiB GPT disk with a Linux partition at each range of sectors
gpt() {
  /usr/bin/python - "$@" <<'PY'
import struct, sys, uuid, zlib
img, parts = sys.argv[1], [map(int, p.split('-')) for p in sys.argv[2:]]
n = 8192
ent = ''
for i, (a, b) in enumerate(parts):
    ent += struct.pack('<16s16sQQQ72s', uuid.UUID('0FC63DAF-8483-4772-8E79-3D69D8477DE4').bytes_le, uuid.UUID(int=i + 1).bytes_le, a, b, 0, ('p%d' % i).encode('utf-16-le'))
ent = ent.ljust(16384, '\0')
def head(cur, other, at):
    h = struct.pack('<8sIIIIQQQQ16sQIII', 'EFI PART', 0x10000, 92, 0, 0, cur, other, 34, n - 34, uuid.UUID(int=99).bytes_le, at, 128, 128, zlib.crc32(ent) & 0xffffffff)
    return (h[:16] + struct.pack('<I', zlib.crc32(h) & 0xffffffff) + h[20:]).ljust(512, '\0')
f = open(img, 'wb')
f.write(('\0' * 446 + struct.pack('<BBBBBBBBII', 0, 0, 2, 0, 0xee, 255, 255, 255, 1, n - 1)).ljust(510, '\0') + '\x55\xaa')
f.write(head(1, n - 1, 2) + ent)
f.seek((n - 33) * 512)
f.write(ent + head(n - 1, 1, n - 33))
f.close()
PY
}
attach() {  # IMAGE: $w, its whole disk
  w=$(hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage "$1" | awk 'NR == 1 { print $1 }')
  [ -n "$w" ] || { echo "not ok - attach $1"; exit 1; }
  devs="$devs $w"
}
said() { tr '\n' ' ' < "$D/out"; }
gpt "$D/sound.img" 40-2047 2048-4095 && gpt "$D/overlap.img" 40-2047 2000-4095 && gpt "$D/map.img" 20-2047 2048-4095 || exit 1
attach "$D/sound.img"; s=$w; attach "$D/overlap.img"; o=$w; attach "$D/map.img"; m=$w
ls -l ${s}s1 ${o}s1 ${o}s2 ${m}s1 | sed 's/^/# /'
r=/dev/r${s#/dev/}
R=; [ "${LINUXFS_DISPOSABLE_GUEST:-0}" != 1 ] || R='sudo -n'
"$D/media-darwin-probe" "${r}s1" "/dev/r${o#/dev/}s2" > "$D/out" 2>&1
grep -q "^${r}s1 .* slices=disjoint\$" "$D/out"; ok $? "two partitions side by side do not overlap ($(said))"
grep -q "s2 .* slices=overlap\$" "$D/out"; ok $? "a partition that begins inside its sibling overlaps it"
if [ -z "$R" ] && [ "$(id -u)" != 0 ]; then
  n=$((n + 1)); echo "ok $n - # SKIP admission: reading the startup disk's extent takes root, and this is not a disposable guest"
  "$D/media-guard-probe" allow "${r}s1" "${s}s1" > "$D/out" 2>&1; rc=$?
  [ $rc = 1 ] && grep -q 'cannot verify startup volume' "$D/out"; ok $? "with no way to read the startup disk's extent, even a sound partition is refused (exit $rc: $(said))"
  echo "1..$n"; exit $bad
fi
boot=$(mount | sed -n 's/^\(.*\) on \/ (.*/\1/p')
$R "$D/media-darwin-probe" "${r}s1" "${r}s2" "/dev/r${boot#/dev/}" > "$D/out" 2>&1
[ "$(grep -c "^$r.* mounts=disjoint slices=disjoint\$" "$D/out")" = 2 ]; ok $? "nothing of theirs is mounted ($(said))"
grep -q "^/dev/r${boot#/dev/} mounts=overlap " "$D/out"; ok $? "and the startup volume's own partition is"
guard() { $R "$D/media-guard-probe" "$@" > "$D/out" 2>&1; rc=$?; }
guard allow "${r}s1" "${s}s1"
[ $rc = 0 ] && grep -q "^held alias ${s}s1 refused" "$D/out"; ok $? "a sound partition is admitted, and its other name refused while it is held (exit $rc: $(said))"
guard deny "/dev/r${o#/dev/}s2" "${o}s2"
[ $rc = 0 ] && grep -q 'partition overlaps a sibling' "$D/out"; ok $? "one that overlaps its sibling is refused, for that (exit $rc: $(said))"
guard deny-metadata "/dev/r${m#/dev/}s1" "${m}s1"
[ $rc = 0 ] && grep -q 'overlaps partition table metadata' "$D/out"; ok $? "and so is one that lies on the partition map, for that (exit $rc: $(said))"
echo "1..$n"
exit $bad
