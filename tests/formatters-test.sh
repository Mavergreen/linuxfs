#!/bin/sh
# Verify product staging and the Mavericks formatter argv contract without touching any disk.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
umask 022
mkdir "$T/built"
for f in lklfuse linuxfs-fs; do touch "$T/built/$f"; done
cat > "$T/built/mke2fs" <<'EOF'
#!/bin/sh
[ "$MKE2FS_CONFIG" = "$(dirname "$0")/mke2fs.conf" ] || exit 80
printf '%s\n' "$@"
exit 29
EOF
cat > "$T/built/mkntfs" <<'EOF'
#!/bin/sh
printf '%s\n' "$@"
exit 30
EOF
cat > "$T/built/mkfs.f2fs" <<'EOF'
#!/bin/sh
printf '%s\n' "$@"
exit 31
EOF
printf 'fixture notice\n' > "$T/built/f2fs-tools-COPYING"
cat > "$T/built/mkfs.btrfs" <<'EOF'
#!/bin/sh
printf '%s\n' "$@"
exit 32
EOF
printf 'fixture notice\n' > "$T/built/btrfs-progs-COPYING"
cat > "$T/built/mkapfs" <<'EOF'
#!/bin/sh
[ "$LC_ALL" = C ] && [ -z "${APFSWrite+x}" ] || exit 81
printf '%s\n' "$@"
exit 33
EOF
printf 'fixture notice\n' > "$T/built/apfsprogs-COPYING"
printf '[defaults]\n' > "$T/built/mke2fs.conf"
printf 'fixture notice\n' > "$T/built/e2fsprogs-COPYING"
printf 'fixture notice\n' > "$T/built/ntfs-3g-COPYING"
printf 'fixture notice\n' > "$T/built/ntfs-3g-COPYING.LIB"
sh "$ROOT/build/fs-bundles.sh" --version 1 --out "$T/mount-only"
sh "$ROOT/build/stage.sh" --built "$T/built" --out "$T/stage" --version 1
base="$T/stage/System/Library/Filesystems"
python_cmd=$(command -v python3 || command -v python)
"$python_cmd" - "$base" "$T/mount-only" <<'PY'
import os, plistlib, sys
expected = {'ext4': ('ext4', '0FC63DAF-8483-4772-8E79-3D69D8477DE4'),
            'ntfs': ('NTFS-linuxfs', 'Windows_NTFS'),
            'btrfs': ('btrfs', '0FC63DAF-8483-4772-8E79-3D69D8477DE4'),
            'apfs': ('APFS', '7C3457EF-0000-11AA-AA11-00306543ECAC'),
            'f2fs': ('F2FS', '0FC63DAF-8483-4772-8E79-3D69D8477DE4')}

def load(path):
    if hasattr(plistlib, 'load'):
        with open(path, 'rb') as stream:
            return plistlib.load(stream)
    return plistlib.readPlist(path)

for fs in ('ext4', 'ntfs', 'btrfs', 'xfs', 'f2fs', 'apfs'):
    bundle = 'macfuse_' + fs + '.fs/Contents'
    current, original = [load(os.path.join(root, bundle, 'Info.plist')) for root in sys.argv[1:]]
    if fs in expected:
        personality, mask = expected[fs]
        keys = current['FSPersonalities'][personality]
        formatter = 'newfs_linuxfs_' + fs
        assert keys.get('FSFormatExecutable') == formatter, 'missing ' + formatter
        resources = os.path.join(sys.argv[1], bundle, 'Resources')
        for name in (formatter, {'ext4': 'mke2fs', 'ntfs': 'mkntfs', 'f2fs': 'mkfs.f2fs', 'btrfs': 'mkfs.btrfs', 'apfs': 'mkapfs'}[fs]):
            assert os.access(os.path.join(resources, name), os.X_OK), name
        assert keys.pop('FSFormatExecutable') == formatter
        assert keys.pop('FSFormatArguments') == ''
        assert keys.pop('FSFormatContentMask') == mask
        assert keys.pop('FSFormatMinimumSize') == {'apfs':268394496, 'btrfs':268394496, 'f2fs':134217728}.get(fs,16777216)
        assert keys.pop('FSFormatMaximumSize') == (68719476736 if fs in ('apfs','btrfs','f2fs') else 17592186044416)
    assert current == original, 'mount or unrelated metadata changed: ' + fs
PY
ext="$base/macfuse_ext4.fs/Contents/Resources/newfs_linuxfs_ext4"
ntfs="$base/macfuse_ntfs.fs/Contents/Resources/newfs_linuxfs_ntfs"
rc=0
"$ext" -v 'SPIKE LABEL' /dev/rdisk42s1 > "$T/actual" || rc=$?
[ "$rc" = 29 ]
printf '%s\n' -t ext4 -L 'SPIKE LABEL' /dev/rdisk42s1 > "$T/expected"
cmp "$T/expected" "$T/actual"
rc=0
"$ntfs" -v SPIKETEST /dev/rdisk42s1 > "$T/actual" || rc=$?
[ "$rc" = 30 ]
printf '%s\n' -Q -L SPIKETEST /dev/disk42s1 > "$T/expected"
cmp "$T/expected" "$T/actual"
f2fs="$base/macfuse_f2fs.fs/Contents/Resources/newfs_linuxfs_f2fs"
rc=0
"$f2fs" -v SPIKETEST /dev/rdisk42s1 > "$T/actual" || rc=$?
[ "$rc" = 31 ]
printf '%s\n' -t 0 -l SPIKETEST /dev/rdisk42s1 > "$T/expected"
cmp "$T/expected" "$T/actual"
btrfs="$base/macfuse_btrfs.fs/Contents/Resources/newfs_linuxfs_btrfs"
rc=0
"$btrfs" -v 'Hello World' /dev/rdisk42s1 > "$T/actual" || rc=$?
[ "$rc" = 32 ]
printf '%s\n' -v 'Hello World' /dev/rdisk42s1 > "$T/expected"
cmp "$T/expected" "$T/actual"
apfs="$base/macfuse_apfs.fs/Contents/Resources/newfs_linuxfs_apfs"
rc=0
APFSWrite=on "$apfs" -v 'Hello World' /dev/rdisk42s1 > "$T/actual" || rc=$?
[ "$rc" = 33 ]
cmp "$T/expected" "$T/actual"
for wrapper in "$ext" "$ntfs" "$f2fs" "$btrfs" "$apfs"; do
    for label in '' a:b a/b ABCDEFGHIJKL "$(printf 'BAD\nLABEL')"; do
        rc=0
        "$wrapper" -v "$label" /dev/rdisk42s1 > "$T/actual" 2>/dev/null || rc=$?
        [ "$rc" = 2 ] || { echo 'invalid label did not exit 2' >&2; exit 1; }
        [ ! -s "$T/actual" ] || { echo 'invalid label reached formatter' >&2; exit 1; }
    done
    for device in /dev/rdisk42 /dev/rdisk42s1s2 /dev/rdisk42s0 /dev/rdisk42s01 /dev/rdisk042s1 /tmp/file.img /dev/rdisk42sx /dev/disk42s1 /dev/../dev/rdisk42; do
        rc=0
        "$wrapper" -v SPIKETEST "$device" > "$T/actual" 2>/dev/null || rc=$?
        [ "$rc" = 2 ] || { echo "invalid device $device did not exit 2" >&2; exit 1; }
        [ ! -s "$T/actual" ] || { echo "invalid device $device reached formatter" >&2; exit 1; }
    done
    rc=0
    "$wrapper" -F SPIKETEST /dev/rdisk42s1 > "$T/actual" 2>/dev/null || rc=$?
    [ "$rc" = 2 ] || { echo 'invalid -F flag did not exit 2' >&2; exit 1; }
    [ ! -s "$T/actual" ] || { echo 'invalid -F flag reached formatter' >&2; exit 1; }
done
for file in mkapfs apfsprogs-COPYING; do
    mv "$T/built/$file" "$T/$file"
    if sh "$ROOT/build/stage.sh" --built "$T/built" --out "$T/partial-$file" --version 1 2>/dev/null; then
        echo "staged formatters without $file" >&2
        exit 1
    fi
    mv "$T/$file" "$T/built/$file"
done
rm "$T/built/f2fs-tools-COPYING"
if sh "$ROOT/build/stage.sh" --built "$T/built" --out "$T/incomplete" --version 1 2>/dev/null; then
    echo 'partial formatter build staged silently' >&2
    exit 1
fi
printf '%s\n' 'formatter staging and argv contract passed'
