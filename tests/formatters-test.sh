#!/bin/sh
# platform: host-agnostic
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/linuxfs-format.XXXXXX")
attached=
trap '[ -z "$attached" ] || hdiutil detach -force "$attached" > /dev/null 2>&1 || :; rm -rf "$T"' EXIT
umask 022
n=0
ok() { n=$((n + 1)); echo "ok $n - $(printf '%s' "$1" | LC_ALL=C tr -d '\000-\037\177-\377')"; }
mkdir "$T/built"
for f in lklfuse linuxfs-fs; do touch "$T/built/$f"; done
cat > "$T/built/mke2fs" <<'EOF'
#!/bin/sh
[ "$LC_ALL" = C ] && [ "$MKE2FS_CONFIG" = "$(dirname "$0")/mke2fs.conf" ] || exit 80
printf '%s\n' "$@"
exit 29
EOF
cat > "$T/built/mkntfs" <<'EOF'
#!/bin/sh
[ "$LC_ALL" = C ] || exit 81
printf '%s\n' "$@"
exit 30
EOF
cat > "$T/built/mkfs.f2fs" <<'EOF'
#!/bin/sh
[ "$LC_ALL" = C ] || exit 81
printf '%s\n' "$@"
exit 31
EOF
printf 'fixture notice\n' > "$T/built/f2fs-tools-COPYING"
cat > "$T/built/mkfs.btrfs" <<'EOF'
#!/bin/sh
[ "$LC_ALL" = C ] || exit 81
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
cat > "$T/built/mkfs.xfs" <<'EOF'
#!/bin/sh
[ "$LC_ALL" = C ] && [ -z "${TEST_DEV+x}" ] || exit 81
printf '%s\n' "$@"
exit 34
EOF
printf 'fixture notice\n' > "$T/built/xfsprogs-COPYING"
printf 'fixture notice\n' > "$T/built/xfsprogs-COPYING.LIB"
for c in e2fsck ntfsfix fsck.f2fs btrfs apfsck; do printf '#!/bin/sh\nexit 0\n' > "$T/built/$c"; chmod 755 "$T/built/$c"; done
printf '[defaults]\n' > "$T/built/mke2fs.conf"
printf 'fixture notice\n' > "$T/built/e2fsprogs-COPYING"
printf 'fixture notice\n' > "$T/built/ntfs-3g-COPYING"
printf 'fixture notice\n' > "$T/built/ntfs-3g-COPYING.LIB"
mkdir -p "$T/built/LinuxFSDiskUtility.bundle/Contents/MacOS"
cp "$ROOT/tools/mip-diskutility/Info.plist" "$T/built/LinuxFSDiskUtility.bundle/Contents/Info.plist"
printf '#!/bin/sh\n' > "$T/built/LinuxFSDiskUtility.bundle/Contents/MacOS/LinuxFSDiskUtility"
chmod 755 "$T/built/LinuxFSDiskUtility.bundle/Contents/MacOS/LinuxFSDiskUtility"
sh "$ROOT/build/fs-bundles.sh" --version 1 --out "$T/mount-only"
sh "$ROOT/build/stage.sh" --built "$T/built" --out "$T/stage" --version 1
base="$T/stage/System/Library/Filesystems"
python_cmd=$(command -v python3 || command -v python)
"$python_cmd" - "$base" "$T/mount-only" <<'PY'
import os, plistlib, sys
expected = {'ext4': ('ext4', 'Linux'),
            'ntfs': ('NTFS-linuxfs', 'Windows_NTFS'),
            'btrfs': ('btrfs', 'Linux'),
            'apfs': ('APFS', '7C3457EF-0000-11AA-AA11-00306543ECAC'),
            'f2fs': ('F2FS', 'Linux'),
            'xfs': ('XFS', 'Linux')}
expected_media = {
    'ntfs': ['EBD0A0A2-B9E5-4433-87C0-68B6B72699C7', 'Partitionless', 'Windows_NTFS'],
    'apfs': ['7C3457EF-0000-11AA-AA11-00306543ECAC', 'Partitionless'],
}
default_media = ['0FC63DAF-8483-4772-8E79-3D69D8477DE4', 'Apple_UNIX_SVR2', 'EBD0A0A2-B9E5-4433-87C0-68B6B72699C7', 'Linux', 'Partitionless']

def load(path):
    if hasattr(plistlib, 'load'):
        with open(path, 'rb') as stream:
            return plistlib.load(stream)
    return plistlib.readPlist(path)

for fs in ('ext4', 'ntfs', 'btrfs', 'xfs', 'f2fs', 'apfs'):
    bundle = 'macfuse_' + fs + '.fs/Contents'
    current, original = [load(os.path.join(root, bundle, 'Info.plist')) for root in sys.argv[1:]]
    assert sorted(current.get('FSMediaTypes', {})) == expected_media.get(fs, default_media), 'FSMediaTypes mismatch: ' + fs
    if fs in expected:
        personality, mask = expected[fs]
        keys = current['FSPersonalities'][personality]
        formatter = 'newfs_linuxfs_' + fs
        assert keys.get('FSFormatExecutable') == formatter, 'missing ' + formatter
        resources = os.path.join(sys.argv[1], bundle, 'Resources')
        for name in (formatter, {'ext4': 'mke2fs', 'ntfs': 'mkntfs', 'f2fs': 'mkfs.f2fs', 'btrfs': 'mkfs.btrfs', 'apfs': 'mkapfs', 'xfs': 'mkfs.xfs'}[fs]):
            assert os.access(os.path.join(resources, name), os.X_OK), name
        checker = {'ext4': 'e2fsck', 'ntfs': 'ntfsfix', 'f2fs': 'fsck.f2fs', 'btrfs': 'btrfs', 'apfs': 'apfsck'}.get(fs)
        assert checker is None or os.access(os.path.join(resources, checker), os.X_OK), checker
        # an XFS bundle has no checker, so no First Aid keys: the comparison with the mount-only bundle below finds any
        if fs != 'xfs':
            assert keys.pop('FSVerificationExecutable') == 'fsck_macfuse_' + fs, 'First Aid verify: ' + fs
            assert keys.pop('FSVerificationArguments') == '-n', 'First Aid verify arguments: ' + fs
            assert keys.pop('FSRepairExecutable') == 'fsck_macfuse_' + fs, 'First Aid repair: ' + fs
            assert keys.pop('FSRepairArguments') == '-y', 'First Aid repair arguments: ' + fs
        assert keys.pop('FSFormatExecutable') == formatter
        assert keys.pop('FSFormatArguments') == ''
        assert keys.pop('FSFormatContentMask') == mask
        assert keys.pop('FSFormatMinimumSize') == {'apfs':268394496, 'btrfs':268394496, 'f2fs':134217728, 'xfs':314572800}.get(fs,16777216)
        max_size = keys.pop('FSFormatMaximumSize')
        assert max_size > 68719476736 and max_size == 17592186044416, (fs, max_size)
    assert current == original, 'mount or unrelated metadata changed: ' + fs
PY
ok "each bundle names its formatter, checker, sizes and media types, and changes nothing else"
ext="$base/macfuse_ext4.fs/Contents/Resources/newfs_linuxfs_ext4"
ntfs="$base/macfuse_ntfs.fs/Contents/Resources/newfs_linuxfs_ntfs"
f2fs="$base/macfuse_f2fs.fs/Contents/Resources/newfs_linuxfs_f2fs"
btrfs="$base/macfuse_btrfs.fs/Contents/Resources/newfs_linuxfs_btrfs"
apfs="$base/macfuse_apfs.fs/Contents/Resources/newfs_linuxfs_apfs"
xfs="$base/macfuse_xfs.fs/Contents/Resources/newfs_linuxfs_xfs"

expect_ok() {
    wrapper=$1 want_rc=$2 label=$3 device=$4
    shift 4
    rc=0
    LC_ALL=en_US.UTF-8 APFSWrite=on TEST_DEV=x "$wrapper" -v "$label" "$device" > "$T/actual" 2>"$T/err" || rc=$?
    [ "$rc" = "$want_rc" ] || { echo "expected rc $want_rc for $wrapper '$label' '$device', got $rc: $(cat "$T/err")" >&2; exit 1; }
    printf '%s\n' "$@" > "$T/expected"
    cmp "$T/expected" "$T/actual" || { echo "argv mismatch for $wrapper '$label' '$device'" >&2; exit 1; }
    ok "${wrapper##*/} '$label' $device runs its formatter, with those arguments"
}

expect_bad() {
    wrapper=$1 label=$2 device=$3
    rc=0
    APFSWrite=on "$wrapper" -v "$label" "$device" > "$T/actual" 2>/dev/null || rc=$?
    [ "$rc" = 2 ] || { echo "invalid ($wrapper '$label' '$device') exited $rc, want 2" >&2; exit 1; }
    [ ! -s "$T/actual" ] || { echo "invalid ($wrapper '$label' '$device') reached formatter" >&2; exit 1; }
    ok "${wrapper##*/} '$label' $device is refused"
}

cafe=$(printf 'Caf\303\251')
eacute=$(printf '\303\251')
emoji=$(printf '\360\237\230\200')
bad_utf8_1=$(printf '\377')
bad_utf8_2=$(printf '\303(')
bad_utf8_overlong=$(printf '\300\257')
bad_utf8_surrogate=$(printf '\355\240\200')

expect_ok "$ext" 29 'SPIKE LABEL' /dev/rdisk942s1 -t ext4 -L 'SPIKE LABEL' /dev/rdisk942s1
expect_ok "$ext" 29 'my backup' /dev/rdisk902 -t ext4 -L 'my backup' /dev/rdisk902
expect_ok "$ext" 29 "$cafe" /dev/rdisk902s1 -t ext4 -L "$cafe" /dev/rdisk902s1
expect_ok "$ext" 29 '0123456789abcdef' /dev/rdisk900 -t ext4 -L '0123456789abcdef' /dev/rdisk900
expect_ok "$ext" 29 'a"b' /dev/rdisk902s1 -t ext4 -L 'a"b' /dev/rdisk902s1

expect_ok "$ntfs" 30 SPIKETEST /dev/rdisk942s1 -Q -L SPIKETEST /dev/rdisk942s1
expect_ok "$ntfs" 30 'My Backup Drive' /dev/rdisk902 -Q -L 'My Backup Drive' /dev/rdisk902
expect_ok "$ntfs" 30 "$cafe" /dev/rdisk902s1 -Q -L "$cafe" /dev/rdisk902s1
expect_ok "$ntfs" 30 '0123456789abcdef0123456789abcdef' /dev/rdisk902s1 -Q -L '0123456789abcdef0123456789abcdef' /dev/rdisk902s1
expect_ok "$ntfs" 30 "0123456789abcdef0123456789abcde$eacute" /dev/rdisk902s1 -Q -L "0123456789abcdef0123456789abcde$eacute" /dev/rdisk902s1

expect_ok "$f2fs" 31 SPIKETEST /dev/rdisk942s1 -t 0 -l SPIKETEST /dev/rdisk942s1
expect_ok "$f2fs" 31 'My Backup Drive' /dev/rdisk902 -t 0 -l 'My Backup Drive' /dev/rdisk902
expect_ok "$f2fs" 31 "$cafe" /dev/rdisk902s1 -t 0 -l "$cafe" /dev/rdisk902s1
s199=$(printf '%0199d' 0 | tr 0 a)
s201=$(printf '%0201d' 0 | tr 0 a)
expect_ok "$f2fs" 31 "$s199$eacute" /dev/rdisk902s1 -t 0 -l "$s199$eacute" /dev/rdisk902s1

expect_ok "$btrfs" 32 'Hello World' /dev/rdisk942s1 -v 'Hello World' /dev/rdisk942s1
expect_ok "$btrfs" 32 'My Backup Drive' /dev/rdisk902 -v 'My Backup Drive' /dev/rdisk902
expect_ok "$btrfs" 32 "$cafe" /dev/rdisk902s1 -v "$cafe" /dev/rdisk902s1
expect_ok "$btrfs" 32 "$s199$eacute" /dev/rdisk902s1 -v "$s199$eacute" /dev/rdisk902s1

expect_ok "$apfs" 33 'Hello World' /dev/rdisk942s1 -v 'Hello World' /dev/rdisk942s1
expect_ok "$apfs" 33 'My Backup Drive' /dev/rdisk902s1 -v 'My Backup Drive' /dev/rdisk902s1
expect_ok "$apfs" 33 "$cafe" /dev/rdisk902s1 -v "$cafe" /dev/rdisk902s1
expect_ok "$apfs" 33 "$s199$eacute" /dev/rdisk902s1 -v "$s199$eacute" /dev/rdisk902s1

# spec: xfsprogs 7.3.0 mkfs/lts_6.1.conf -- the features Linux 6.1 made by default, each named, so a newer mkfs.xfs adds none
expect_xfs() {
    expect_ok "$xfs" 34 "$1" "$2" -f -K -m crc=1,finobt=1,rmapbt=0,reflink=1,inobtcount=1,bigtime=1,metadir=0,autofsck=0 \
        -i sparse=1,nrext64=0,exchange=0 -n parent=0 -b size=4096 -L "$1" "$2"
}
expect_xfs SPIKETEST /dev/rdisk942s1
expect_xfs 'My Backup' /dev/rdisk902
expect_xfs "$cafe" /dev/rdisk902s1
expect_xfs 0123456789ab /dev/rdisk902s1
expect_xfs "0123456789$eacute" /dev/rdisk902s1
expect_xfs -N /dev/rdisk902s1

for wrapper in "$ext" "$ntfs" "$f2fs" "$btrfs" "$apfs" "$xfs"; do
    for label in '' a/b "$(printf 'BAD\nLABEL')" "$(printf 'BAD\rLABEL')" "$(printf 'BAD\tLABEL')" \
        "$(printf 'BAD\001LABEL')" "$(printf 'BAD\177LABEL')" \
        "$bad_utf8_1" "$bad_utf8_2" "$bad_utf8_overlong" "$bad_utf8_surrogate"; do
        expect_bad "$wrapper" "$label" /dev/rdisk942s1
    done
    for device in /dev/rdisk942s1s2 /dev/rdisk942s0 /dev/rdisk942s01 /dev/rdisk0942s1 /dev/rdisk0942 /tmp/file.img /dev/rdisk942sx /dev/disk942 /dev/disk942s1 /dev/../dev/rdisk942 /dev/rdisk; do
        expect_bad "$wrapper" SPIKETEST "$device"
    done
    rc=0
    "$wrapper" -F SPIKETEST /dev/rdisk942s1 > "$T/actual" 2>/dev/null || rc=$?
    [ "$rc" = 2 ] || { echo 'invalid -F flag did not exit 2' >&2; exit 1; }
    [ ! -s "$T/actual" ] || { echo 'invalid -F flag reached formatter' >&2; exit 1; }
    ok "${wrapper##*/} -F is refused"
done

expect_bad "$ext" '0123456789abcdefg' /dev/rdisk942s1
expect_bad "$ext" "0123456789abcde$eacute" /dev/rdisk942s1
expect_bad "$xfs" 0123456789abc /dev/rdisk942s1
expect_bad "$xfs" "0123456789a$eacute" /dev/rdisk942s1
expect_bad "$ntfs" '0123456789abcdef0123456789abcdef0' /dev/rdisk942s1
expect_bad "$ntfs" "0123456789abcdef0123456789abcde$emoji" /dev/rdisk942s1
for bad_ntfs in 'a"b' 'a*b' 'a:b' 'a<b' 'a>b' 'a?b' 'a\b' 'a|b'; do
    expect_bad "$ntfs" "$bad_ntfs" /dev/rdisk942s1
done
for w in "$f2fs" "$btrfs" "$apfs"; do expect_bad "$w" "$s201" /dev/rdisk942s1; expect_bad "$w" "$s199$eacute$eacute" /dev/rdisk942s1; done
# spec: tools/fsrules.h fsrules_label_ok -- the names mount would show differently, refused by every formatter
for w in "$ext" "$ntfs" "$f2fs" "$btrfs" "$apfs" "$xfs"; do for l in 'a:b' 'a,b' 'a=b' 'a\b' .hidden; do expect_bad "$w" "$l" /dev/rdisk942s1; done; done
# spec: tools/fsrules.h fsrules_label_ok -- the formatters' perl and the C rules give one verdict on every name, for every format
FSRULES_TEST_DIR=$T/fsrules sh "$ROOT/tests/fsrules-test.sh" > /dev/null || { echo 'fsrules-test failed' >&2; exit 1; }
ok 'the C rules pass their own test'
for pair in ext4:"$ext" ntfs:"$ntfs" f2fs:"$f2fs" btrfs:"$btrfs" apfs:"$apfs" xfs:"$xfs"; do
    fs=${pair%%:*} w=${pair#*:}
    for l in 'my data' "$cafe" "$emoji" a SPIKETEST x.y 'a b' a/b a:b a,b a=b 'a\b' .x .. "$(printf 'a\tb')" "$bad_utf8_1" "$bad_utf8_2" \
        "$bad_utf8_surrogate" '' 'a"b' 'a*b' 'a<b' 'a>b' 'a?b' 'a|b' 0123456789abcdef 0123456789abcdefg "$s199$eacute" "$s201" \
        0123456789abcdef0123456789abcdef 0123456789abcdef0123456789abcdef0 "0123456789abcde$eacute" 0123456789ab 0123456789abc "0123456789a$eacute"; do
        c=0; "$T/fsrules/fsrules-test" --label-ok "$fs" "$l" || c=1
        p=0; APFSWrite=on "$w" -v "$l" /dev/rdisk942s1 > /dev/null 2>&1 || { r=$?; [ "$r" = 2 ] && p=1; }
        [ "$c" = "$p" ] || { echo "$fs: '$l': the C rules say $c, the formatter $p (1: refused)" >&2; exit 1; }
        ok "$fs '$l': the C rules and the formatter agree"
    done
done
expect_bad "$apfs" SPIKETEST /dev/rdisk902
expect_bad "$apfs" SPIKETEST /dev/rdisk942
for file in mkapfs apfsprogs-COPYING mkfs.xfs xfsprogs-COPYING xfsprogs-COPYING.LIB e2fsck ntfsfix fsck.f2fs btrfs apfsck LinuxFSDiskUtility.bundle LinuxFSDiskUtility.bundle/Contents/Info.plist LinuxFSDiskUtility.bundle/Contents/MacOS/LinuxFSDiskUtility; do
    name=$(echo "$file" | tr / -)
    mv "$T/built/$file" "$T/$name"
    if sh "$ROOT/build/stage.sh" --built "$T/built" --out "$T/partial-$name" --version 1 2>/dev/null; then
        echo "staged formatters without $file" >&2
        exit 1
    fi
    mv "$T/$name" "$T/built/$file"
    ok "no stage without $file"
done
rm "$T/built/f2fs-tools-COPYING"
if sh "$ROOT/build/stage.sh" --built "$T/built" --out "$T/incomplete" --version 1 2>/dev/null; then
    echo 'partial formatter build staged silently' >&2
    exit 1
fi
ok 'no stage without f2fs-tools-COPYING'
# spec: build/fs-bundles.sh FSFormatMinimumSize -- a device under its bundle's minimum is refused with both sizes, and no
#       formatter runs; the devices are attached image files, so only a Mac has them
if command -v hdiutil > /dev/null 2>&1; then
    mib=1048576
    # spec: tests/formatters-test.sh attach -- attach LAYOUT BYTES sets $attached to the whole disk and $raw to what the formatter is given
    attach() {
        rm -f "$T/size.sparseimage"
        # platform: guarded macOS-only call -- command -v hdiutil
        hdiutil create -type SPARSE -layout "$1" -sectors "$(($2 / 512))" "$T/size" > /dev/null
        # platform: guarded macOS-only call -- command -v hdiutil
        attached=$(hdiutil attach -nomount "$T/size.sparseimage" | awk 'NR == 1 { print $1 }')
        [ -n "$attached" ] || { echo "cannot attach a $2-byte image" >&2; exit 1; }
        raw=/dev/r${attached#/dev/}
        [ "$1" = NONE ] || raw=${raw}s1
    }
    # platform: guarded macOS-only call -- command -v hdiutil
    detach() { hdiutil detach "$attached" > /dev/null; attached=; }
    expect_small() {
        wrapper=$1 message=$2
        rc=0
        APFSWrite=on "$wrapper" -v SMALL "$raw" > "$T/actual" 2> "$T/err" || rc=$?
        [ "$rc" = 1 ] && grep -Eqx "linuxfs formatter: $message" "$T/err" ||
            { echo "too small ($wrapper $raw): want 1 and '$message', got $rc: $(cat "$T/err")" >&2; exit 1; }
        [ ! -s "$T/actual" ] || { echo "too small ($wrapper $raw) reached formatter" >&2; exit 1; }
        ok "${wrapper##*/}: $message"
    }
    expect_reached() {
        rc=0
        APFSWrite=on "$1" -v BIG "$raw" > "$T/actual" 2> "$T/err" || rc=$?
        [ "$rc" = "$2" ] || { echo "large enough ($1 $raw): want the formatter's $2, got $rc: $(cat "$T/err")" >&2; exit 1; }
        ok "${1##*/}: a volume just large enough reaches its formatter"
    }
    for row in "$ext:29:ext4:16777216:16:15" "$ntfs:30:NTFS:16777216:16:15" "$f2fs:31:F2FS:134217728:128:127" "$btrfs:32:Btrfs:268394496:256:254" "$xfs:34:XFS:314572800:300:299"; do
        IFS=: read -r w want name min need have <<ROW
$row
ROW
        attach NONE "$((min - mib))"
        expect_small "$w" "$name needs at least $need MiB; this is $have MiB"
        detach
        attach NONE "$min"
        expect_reached "$w" "$want"
        detach
    done
    attach NONE "$((268394496 - 512))"
    expect_small "$btrfs" 'Btrfs needs at least 256 MiB; this is 255 MiB'
    detach
    attach MBRSPUD "$((268394496 - mib))"
    expect_small "$apfs" 'APFS needs at least 256 MiB; this is 25[0-4] MiB'
    detach
    attach MBRSPUD "$((268394496 + mib))"
    expect_reached "$apfs" 33
    detach
else
    echo '# no hdiutil: the suites job, on 10.9, tests the too-small refusals'
fi
echo "1..$n"
