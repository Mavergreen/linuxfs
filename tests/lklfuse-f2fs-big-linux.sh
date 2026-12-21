#!/bin/sh
# platform: host-agnostic -- on the Linux host (build/linux-host.sh, LINUX_HOST_FUSE=1), building lklfuse if need be
#   usage: lklfuse-f2fs-big-linux.sh
#          A big F2FS volume mounts and takes a file (patches/lkl/0021 and 0022). Before them, LKL's largest buddy
#          block was 4 MiB, and F2FS's segment manager wants one contiguous block of 192 bytes per 2 MiB segment:
#          40 GiB mounted, 48 GiB failed "Failed to initialize F2FS segment manager (-12)" whatever mb= was
#          (measured on 10.9). Also checks, from the kernel's own "Memory:" line, that lklfuse gives F2FS memory in
#          proportion to its disk and every other type 64 MiB, and that the bigger max order's memory map (up to
#          14 MiB) still leaves an ext4 mount at least 44 MiB. The images are sparse: mkfs.f2fs writes about 2 MiB
#          per GiB. Skips (77) off Linux or without /dev/fuse. Builds lklfuse (LKLFUSE, default
#          /work/gate0-linux/out/lklfuse) when it is missing.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LKLFUSE=${LKLFUSE:-/work/gate0-linux/out/lklfuse}
. "$ROOT/tests/lib/fuse-answers.sh"
[ "$(uname -s)" = Linux ] || { echo "lklfuse-f2fs-big-linux.sh: Linux host only" >&2; exit 77; }
[ -c /dev/fuse ] || { echo "lklfuse-f2fs-big-linux.sh: no /dev/fuse (LINUX_HOST_FUSE=1?)" >&2; exit 77; }
if [ ! -x "$LKLFUSE" ]; then
  sh "$ROOT/build/build-lkl-linux.sh" "$(dirname "$LKLFUSE")" > "${TMPDIR:-/tmp}/lklfuse-f2fs-big-build.log" 2>&1 &&
    [ -x "$LKLFUSE" ] || { echo "lklfuse-f2fs-big-linux.sh: building lklfuse failed:" >&2; tail -20 "${TMPDIR:-/tmp}/lklfuse-f2fs-big-build.log" >&2; exit 1; }
fi
W=$(mktemp -d "${TMPDIR:-/tmp}/lklfuse-f2fs-big.XXXXXX")
# platform: fusermount3 under Ubuntu's AppArmor cannot enter a 0700 mount point (see lklfuse-gone-linux.sh)
MNT=$(mktemp -d /tmp/lklfuse-f2fs-big-mnt.XXXXXX); chmod 755 "$MNT"
pid=
trap 'fusermount3 -uz "$MNT" 2>/dev/null; [ -z "$pid" ] || kill -9 "$pid" 2>/dev/null; rm -rf "$W"; rmdir "$MNT" 2>/dev/null' EXIT
n=0 bad=0
ok() { n=$((n + 1)); if [ "$1" = 0 ]; then echo "ok $n - $2"; else echo "not ok $n - $2"; bad=1; fi; }

# mounted TYPE IMAGE: lklfuse serves IMAGE on $MNT, answers, takes a file and gives it back, then unmounts and exits 0
mounted() {
  "$LKLFUSE" -f -o "type=$1" "$2" "$MNT" > "$W/log" 2>&1 &
  pid=$!
  if fuse_up "$MNT" "$pid" && echo hello > "$MNT/f" && [ "$(cat "$MNT/f")" = hello ]; then r=0; else r=1; fi
  fusermount3 -u "$MNT" 2>/dev/null
  i=0; while kill -0 "$pid" 2>/dev/null && [ $i -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
  kill -9 "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; pid=
  [ $r -eq 0 ] || sed 's/^/#   /' "$W/log" | grep -iE 'f2fs|memory|mount|error' | tail -n 8
  return $r
}
# memory_kib / available_kib: the kernel's total and available memory, from "Memory: 62284K/65536K available" in the last log
memory_kib() { sed -n 's/.*Memory: [0-9]*K\/\([0-9]*\)K available.*/\1/p' "$W/log" | head -n 1; }
available_kib() { sed -n 's/.*Memory: \([0-9]*\)K\/[0-9]*K available.*/\1/p' "$W/log" | head -n 1; }

for g in 64 256; do
  truncate -s "${g}G" "$W/f2fs.img" && mkfs.f2fs -q -f "$W/f2fs.img" > /dev/null; ok $? "a ${g} GiB F2FS disk (sparse)"
  mounted f2fs "$W/f2fs.img"; ok $? "the ${g} GiB F2FS volume mounts and takes a file (the 4 MiB block cap failed it from 48 GiB)"
  want=$(( (80 + g / 2) * 1024 ))
  [ "$(memory_kib)" = "$want" ]; ok $? "F2FS gets 80 MiB plus half a MiB per GiB: $(memory_kib)K, want ${want}K"
  rm -f "$W/f2fs.img"
done

truncate -s 64G "$W/ext4.img" && mkfs.ext4 -q -F "$W/ext4.img"; ok $? "a 64 GiB ext4 disk (sparse)"
mounted ext4 "$W/ext4.img"; ok $? "the ext4 volume mounts"
[ "$(memory_kib)" = 65536 ]; ok $? "every other type keeps 64 MiB: $(memory_kib)K"
a=$(available_kib); [ "${a:-0}" -ge 45056 ]; ok $? "and the order-17 memory map leaves it at least 44 MiB: ${a:-none}K available"
echo "1..$n"; exit $bad
