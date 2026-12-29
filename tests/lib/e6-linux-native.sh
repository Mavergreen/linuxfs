#!/bin/sh
# platform: Linux, root with loop mount permission; checks a maker image independently.
set -eu
test "$#" -eq 1 || { echo "usage: e6-linux-native.sh ARTIFACT_DIR" >&2; exit 2; }
artifact=$1
root=$(cd "$(dirname "$0")/../.." && pwd)
test -f "$artifact/manifest.json" || { echo "E6 native: missing manifest" >&2; exit 1; }
test -f "$artifact/disk.img" || { echo "E6 native: missing image" >&2; exit 1; }
variant=$(python3 -B - "$artifact/manifest.json" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    print(json.load(f)['variant'])
PY
)
case $variant in
    ext4-metadata-csum-seed) feature=metadata_csum_seed ;;
    ext4-inline-data) feature=inline_data ;;
    ext4-bigalloc-16k) feature=bigalloc ;;
    ext3-journal) feature=has_journal ;;
    *) echo "E6 native: unknown variant: $variant" >&2; exit 1 ;;
esac
if ! header=$(dumpe2fs -h "$artifact/disk.img" 2>&1); then
    echo 'E6 native: dumpe2fs could not read maker image' >&2
    exit 1
fi
if ! printf '%s\n' "$header" | grep "^Filesystem features:.* $feature" >/dev/null; then
    echo "E6 native: missing $feature feature" >&2; exit 1
fi
if test "$variant" = ext3-journal; then
    if ! printf '%s\n' "$header" | grep '^Journal inode: *8$' >/dev/null; then
        echo 'E6 native: ext3 journal inode is absent' >&2; exit 1
    fi
    if printf '%s\n' "$header" | grep -E '^Filesystem features:.* (extent|64bit|metadata_csum)( |$)' >/dev/null; then
        echo 'E6 native: ext3 fixture has ext4-only features' >&2; exit 1
    fi
fi
if test "$variant" = ext4-bigalloc-16k; then
    if ! dumpe2fs -h "$artifact/disk.img" 2>/dev/null | grep '^Cluster size: *16384$' >/dev/null; then
        echo "E6 native: wrong bigalloc cluster size" >&2; exit 1
    fi
    inode=$(debugfs -R 'stat /payload/probe.txt' "$artifact/disk.img" 2>&1)
    printf '%s\n' "$inode" | grep 'Blockcount: 32' >/dev/null || {
        echo "E6 native: probe file did not allocate one 16 KiB cluster" >&2; exit 1;
    }
fi
if test "$variant" = ext4-inline-data; then
    inode=$(debugfs -R 'stat /payload/tiny.txt' "$artifact/disk.img" 2>&1)
    printf '%s\n' "$inode" | grep 'Size of inline data:' >/dev/null || {
        echo "E6 native: tiny file is not stored inline" >&2; exit 1;
    }
    printf '%s\n' "$inode" | grep 'Blockcount: 0' >/dev/null || {
        echo "E6 native: tiny file has allocated blocks" >&2; exit 1;
    }
fi
mnt=$(mktemp -d "${TMPDIR:-/tmp}/e6-native.XXXXXX")
mounted=0
finish() { if test "$mounted" -eq 1; then umount "$mnt"; fi; rmdir "$mnt"; }
trap finish EXIT HUP INT TERM
check_fs() {
    if output=$(LC_ALL=C e2fsck -fn "$artifact/disk.img" 2>&1); then rc=0; else rc=$?; fi
    printf '%s\n' "$output"
    if test "$rc" -ne 0; then
        echo "E6 native: e2fsck exited $rc" >&2
        return 1
    fi
    if printf '%s\n' "$output" | grep -Eiq '[?][[:space:]]*no([[:space:]]|$)'; then
        echo 'E6 native: unresolved e2fsck prompt despite rc0' >&2
        return 1
    fi
}
check_fs
mount -o loop,ro "$artifact/disk.img" "$mnt"
mounted=1
python3 -B "$root/tests/lib/e6-native-readback.py" "$mnt" "$artifact/manifest.json"
umount "$mnt"
mounted=0
check_fs
