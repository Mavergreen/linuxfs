#!/bin/sh
# platform: Linux, root with loop mount permission; checks a maker image independently.
set -eu
test "$#" -eq 1 || { echo "usage: e6-linux-native.sh ARTIFACT_DIR" >&2; exit 2; }
artifact=$1
root=$(cd "$(dirname "$0")/../.." && pwd)
test -f "$artifact/manifest.json" || { echo "E6 native: missing manifest" >&2; exit 1; }
test -f "$artifact/disk.img" || { echo "E6 native: missing image" >&2; exit 1; }
if ! dumpe2fs -h "$artifact/disk.img" 2>/dev/null | grep '^Filesystem features:.* metadata_csum_seed' >/dev/null; then
    echo "E6 native: missing metadata_csum_seed feature" >&2; exit 1
fi
mnt=$(mktemp -d "${TMPDIR:-/tmp}/e6-native.XXXXXX")
mounted=0
finish() { if test "$mounted" -eq 1; then umount "$mnt"; fi; rmdir "$mnt"; }
trap finish EXIT HUP INT TERM
e2fsck -fn "$artifact/disk.img"
mount -o loop,ro "$artifact/disk.img" "$mnt"
mounted=1
python3 -B "$root/tests/lib/e6-native-readback.py" "$mnt" "$artifact/manifest.json"
umount "$mnt"
mounted=0
e2fsck -fn "$artifact/disk.img"
