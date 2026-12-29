#!/bin/sh
# platform: Linux root with /dev/fuse and loop mounts; bounded diagnostic only
# usage: open-unlink-run-linux.sh LKLFUSE OUT
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
L=$1 OUT=$2
mkdir -p "$OUT"
N=$(mktemp -d /tmp/open-unlink-native.XXXXXX) || exit 1
F=$(mktemp -d /tmp/open-unlink-fuse.XXXXXX) || exit 1
R=$(mktemp -d /tmp/open-unlink-readback.XXXXXX) || exit 1
chmod 755 "$N" "$F" "$R"
pid=
cleanup() {
  mountpoint -q "$N" && umount "$N"
  mountpoint -q "$F" && fusermount3 -uz "$F"
  mountpoint -q "$R" && umount "$R"
  [ -z "$pid" ] || kill "$pid" 2>/dev/null || :
  rmdir "$N" "$F" "$R" 2>/dev/null || :
}
trap cleanup EXIT HUP INT TERM
sha256sum "$L" "$ROOT/tests/lib/open-unlink-probe.py" > "$OUT/sources.sha256"
truncate -s 64M "$OUT/native.img"
mkfs.ext4 -q -F "$OUT/native.img" > "$OUT/mkfs.log" 2>&1 || exit 1
cp --sparse=always "$OUT/native.img" "$OUT/fuse.img" || exit 1

mount -t ext4 -o loop "$OUT/native.img" "$N" > "$OUT/native-mount.log" 2>&1 || exit 1
python3 -B "$ROOT/tests/lib/open-unlink-probe.py" "$N" "$OUT/native.json" > "$OUT/native.log" 2>&1
native_rc=$?
umount "$N" > "$OUT/native-unmount.log" 2>&1 || exit 1

"$L" -f -o type=ext4 "$OUT/fuse.img" "$F" > "$OUT/daemon.log" 2>&1 &
pid=$!
i=0
until mountpoint -q "$F" || ! kill -0 "$pid" 2>/dev/null; do
  i=$((i + 1)); [ "$i" -lt 150 ] || break; sleep 0.1
done
if mountpoint -q "$F"; then
  python3 -B "$ROOT/tests/lib/open-unlink-probe.py" "$F" "$OUT/fuse.json" > "$OUT/fuse.log" 2>&1
  fuse_rc=$?
  fusermount3 -u "$F" > "$OUT/fuse-unmount.log" 2>&1 || exit 1
else
  fuse_rc=125
  echo 'FUSE mount did not become ready' > "$OUT/fuse.log"
fi
wait "$pid"; daemon_rc=$?; pid=

expected_sha=$(python3 -c 'import hashlib; print(hashlib.sha256(b"N" * 256).hexdigest())')
for case in native fuse; do
  cp --sparse=always "$OUT/$case.img" "$OUT/$case-check.img" || exit 1
  e2fsck -E journal_only -y "$OUT/$case-check.img" > "$OUT/$case-journal.log" 2>&1 || exit 1
  e2fsck -fn "$OUT/$case-check.img" > "$OUT/$case-fsck.log" 2>&1
  echo $? > "$OUT/$case-fsck.rc"
  mount -t ext4 -o ro,loop "$OUT/$case-check.img" "$R" > "$OUT/$case-readback-mount.log" 2>&1 || exit 1
  find "$R" -maxdepth 2 -mindepth 1 -not -path "$R/lost+found*" -printf '%P\n' | sort > "$OUT/$case-readback-names.log" 2>&1
  names_rc=$?
  sha256sum "$R/r/old" > "$OUT/$case-readback-sha.log" 2>&1
  sha_rc=$?
  if [ "$names_rc" -eq 0 ] && [ "$sha_rc" -eq 0 ] &&
     [ "$(cat "$OUT/$case-readback-names.log")" = "$(printf 'r\nr/old')" ] &&
     [ "$(cut -d' ' -f1 "$OUT/$case-readback-sha.log")" = "$expected_sha" ]; then
    echo 0 > "$OUT/$case-readback.rc"
  else
    echo 1 > "$OUT/$case-readback.rc"
  fi
  umount "$R" > "$OUT/$case-readback-unmount.log" 2>&1 || exit 1
done
printf 'native_rc=%s\nfuse_rc=%s\ndaemon_rc=%s\n' "$native_rc" "$fuse_rc" "$daemon_rc" > "$OUT/status"
cat "$OUT/status"
test "$native_rc" -eq 0 && test "$daemon_rc" -eq 0 || exit 1
for case in native fuse; do
  test "$(cat "$OUT/$case-fsck.rc")" -eq 0 || exit 1
  test "$(cat "$OUT/$case-readback.rc")" -eq 0 || exit 1
done
test "$fuse_rc" -eq 0
