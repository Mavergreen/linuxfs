#!/bin/sh
# platform: Linux privileged container, isolated writable work volume.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
trial=$(mktemp -d "${TMPDIR:-/tmp}/e6-maker.XXXXXX")
mnt=$(mktemp -d "${TMPDIR:-/tmp}/e6-change.XXXXXX")
mounted=0
finish() {
    rc=$?
    trap - EXIT
    if test "$mounted" -eq 1 && ! umount "$mnt"; then
        echo "E6 could not unmount $mnt" >&2
        rc=1
    fi
    if ! rmdir "$mnt"; then rc=1; fi
    if test "$rc" -eq 0; then
        if ! rm -rf "$trial"; then rc=1; fi
    fi
    if test "$rc" -ne 0; then echo "E6 failure evidence: $trial" >&2; fi
    exit "$rc"
}
trap finish EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
artifact=$(python3 -B "$root/tests/lib/e6-linux-maker.py" "$trial")
test "$(python3 -B "$root/tests/lib/e6-linux-maker.py" "$trial")" = "$artifact"
sh "$root/tests/lib/e6-linux-native.sh" "$artifact" >/dev/null
echo 'ok 1 - Linux mkfs image matches the maker manifest through native mount and e2fsck'
cp -a "$artifact" "$trial/altered"
mount -o loop,rw "$trial/altered/disk.img" "$mnt"
mounted=1
printf 'changed bytes\n' > "$mnt/payload/letter.txt"
umount "$mnt"
mounted=0
if sh "$root/tests/lib/e6-linux-native.sh" "$trial/altered" >"$trial/altered.log" 2>&1; then
    echo 'not ok 2 - altered bytes were accepted'; exit 1
fi
grep -q 'content differs: payload/letter.txt' "$trial/altered.log" || { cat "$trial/altered.log"; exit 1; }
echo 'ok 2 - altered file bytes turn native readback red'
cp -a "$artifact" "$trial/extra-directory"
mount -o loop,rw "$trial/extra-directory/disk.img" "$mnt"
mounted=1
mkdir "$mnt/unexpected-empty"
umount "$mnt"
mounted=0
if sh "$root/tests/lib/e6-linux-native.sh" "$trial/extra-directory" >"$trial/extra-directory.log" 2>&1; then
    echo 'not ok 3 - unexpected empty directory was accepted'; exit 1
fi
grep -q 'directory set differs:' "$trial/extra-directory.log" || { cat "$trial/extra-directory.log"; exit 1; }
echo 'ok 3 - unexpected empty directory turns native readback red'
cp -a "$artifact" "$trial/missing"
rm "$trial/missing/manifest.json"
if sh "$root/tests/lib/e6-linux-native.sh" "$trial/missing" >"$trial/missing.log" 2>&1; then
    echo 'not ok 4 - absent manifest was accepted'; exit 1
fi
grep -q 'missing manifest' "$trial/missing.log" || { cat "$trial/missing.log"; exit 1; }
echo 'ok 4 - absent manifest turns native readback red'
mkdir "$trial/poisoned"
cp -a "$artifact" "$trial/poisoned/"
python3 -B - "$trial/poisoned/$(basename "$artifact")/manifest.json" <<'PY'
import json, sys
p = sys.argv[1]
with open(p) as f:
    doc = json.load(f)
doc['entries']['payload/letter.txt']['sha256'] = '0' * 64
with open(p, 'w') as f:
    json.dump(doc, f)
PY
if python3 -B "$root/tests/lib/e6-linux-maker.py" "$trial/poisoned" >"$trial/poisoned.log" 2>&1; then
    echo 'not ok 5 - poisoned cached manifest was accepted'; exit 1
fi
grep -q 'cached manifest differs from current recipe' "$trial/poisoned.log" || { cat "$trial/poisoned.log"; exit 1; }
echo 'ok 5 - a poisoned cached manifest is refused'
inline=$(python3 -B "$root/tests/lib/e6-linux-maker.py" --variant inline_data "$trial")
test "$(python3 -B "$root/tests/lib/e6-linux-maker.py" --variant inline_data "$trial")" = "$inline"
sh "$root/tests/lib/e6-linux-native.sh" "$inline" >"$trial/inline.log" 2>&1 || { cat "$trial/inline.log"; exit 1; }
echo 'ok 6 - inline_data fixture has an inline inode and passes native mount, manifest, and e2fsck'
cp -a "$inline" "$trial/inline-altered"
mount -o loop,rw "$trial/inline-altered/disk.img" "$mnt"
mounted=1
printf 'tiny-inline-fail' > "$mnt/payload/tiny.txt"
umount "$mnt"
mounted=0
if sh "$root/tests/lib/e6-linux-native.sh" "$trial/inline-altered" >"$trial/inline-altered.log" 2>&1; then
    echo 'not ok 7 - changed inline file bytes were accepted'; exit 1
fi
grep -q 'content differs: payload/tiny.txt' "$trial/inline-altered.log" || { cat "$trial/inline-altered.log"; exit 1; }
echo 'ok 7 - changed inline file bytes turn native readback red'
cp -a "$inline" "$trial/not-inline"
mkdir -p "$trial/noninline-source/payload"
python3 -B - "$trial/noninline-source/payload/tiny.txt" <<'PY'
import sys
with open(sys.argv[1], 'wb') as f:
    f.write(b'X' * 4096)
PY
mkfs.ext4 -q -F -O inline_data -d "$trial/noninline-source" "$trial/not-inline/disk.img"
if sh "$root/tests/lib/e6-linux-native.sh" "$trial/not-inline" >"$trial/not-inline.log" 2>&1; then
    echo 'not ok 8 - a non-inline inode on an inline_data filesystem was accepted'; exit 1
fi
grep -q 'tiny file is not stored inline' "$trial/not-inline.log" || { cat "$trial/not-inline.log"; exit 1; }
echo 'ok 8 - the feature bit alone cannot stand in for an inline inode'
rm -rf "$trial/altered" "$trial/extra-directory" "$trial/missing" "$trial/poisoned" \
       "$trial/inline-altered" "$trial/not-inline" "$trial/noninline-source"
big=$(python3 -B "$root/tests/lib/e6-linux-maker.py" --variant bigalloc "$trial")
test "$(python3 -B "$root/tests/lib/e6-linux-maker.py" --variant bigalloc "$trial")" = "$big"
sh "$root/tests/lib/e6-linux-native.sh" "$big" >"$trial/big.log" 2>&1 || { cat "$trial/big.log"; exit 1; }
echo 'ok 9 - bigalloc fixture uses 16 KiB clusters and passes native mount, manifest, and e2fsck'
cp -a "$big" "$trial/wrong-cluster"
mkdir -p "$trial/wrong-source/payload"
printf bigalloc-probe > "$trial/wrong-source/payload/probe.txt"
mkfs.ext4 -q -F -O bigalloc -C 32768 -d "$trial/wrong-source" "$trial/wrong-cluster/disk.img"
dumpe2fs -h "$trial/wrong-cluster/disk.img" 2>/dev/null | grep '^Filesystem features:.* bigalloc' >/dev/null
dumpe2fs -h "$trial/wrong-cluster/disk.img" 2>/dev/null | grep '^Cluster size: *32768$' >/dev/null
e2fsck -fn "$trial/wrong-cluster/disk.img" >/dev/null
if sh "$root/tests/lib/e6-linux-native.sh" "$trial/wrong-cluster" >"$trial/wrong-cluster.log" 2>&1; then
    echo 'not ok 10 - wrong cluster size was accepted'; exit 1
fi
grep -q 'wrong bigalloc cluster size' "$trial/wrong-cluster.log" || { cat "$trial/wrong-cluster.log"; exit 1; }
echo 'ok 10 - bigalloc feature bit with wrong cluster size turns red'
rm -rf "$trial/wrong-cluster" "$trial/wrong-source"
cp -a "$big" "$trial/big-altered"
mount -o loop,rw "$trial/big-altered/disk.img" "$mnt"
mounted=1
printf changed-bigalloc > "$mnt/payload/probe.txt"
umount "$mnt"
mounted=0
if sh "$root/tests/lib/e6-linux-native.sh" "$trial/big-altered" >"$trial/big-altered.log" 2>&1; then
    echo 'not ok 11 - changed bigalloc file bytes were accepted'; exit 1
fi
grep -q 'content differs: payload/probe.txt' "$trial/big-altered.log" || { cat "$trial/big-altered.log"; exit 1; }
echo 'ok 11 - changed bigalloc file bytes turn native readback red'
echo '1..11'
