#!/bin/sh
# Throwaway metadata probe. Stages bundles only; never installs or formats.
set -eu
[ "$#" -ge 2 ] && [ "$#" -le 3 ] || { echo "usage: $0 FS-BUNDLES-SCRIPT NEW-STAGING-DIRECTORY [FORMAT]" >&2; exit 2; }
builder=$1
stage=$2
formats=${3:-'ext4 ntfs'}
mkdir "$stage"
sh "$builder" --version 0 --out "$stage/base"
for fs in $formats; do
    case "$fs" in
        ext4) original=ext4; mask=0FC63DAF-8483-4772-8E79-3D69D8477DE4 ;;
        ntfs) original=NTFS-linuxfs; mask=Windows_NTFS ;;
        btrfs) original=btrfs; mask=0FC63DAF-8483-4772-8E79-3D69D8477DE4 ;;
        f2fs) original=F2FS; mask=0FC63DAF-8483-4772-8E79-3D69D8477DE4 ;;
        apfs) original=APFS; mask=7C3457EF-0000-11AA-AA11-00306543ECAC ;;
        *) exit 2 ;;
    esac
    name="linuxfs_erase_spike_$fs"
    bundle="$stage/$name.fs"
    mv "$stage/base/macfuse_$fs.fs" "$bundle"
    plist="$bundle/Contents/Info.plist"
    pb=/usr/libexec/PlistBuddy
    "$pb" -c "Set :CFBundleIdentifier dev.mavergreen.$name" -c "Set :CFBundleName $name" "$plist"
    "$pb" -c "Copy :FSPersonalities:$original :FSPersonalities:EraseSpike-$fs" -c "Delete :FSPersonalities:$original" "$plist"
    p=":FSPersonalities:EraseSpike-$fs"
    "$pb" -c "Delete :FSMediaTypes" -c "Delete $p:FSMountExecutable" -c "Delete $p:FSMountArguments" \
        -c "Set $p:FSName Erase Spike $fs" \
        -c "Add $p:FSFormatExecutable string newfs_erase_spike" \
        -c "Add $p:FSFormatArguments string" \
        -c "Add $p:FSFormatContentMask string $mask" \
        -c "Add $p:FSFormatMinimumSize integer 16777216" "$plist"
    mkdir "$bundle/Contents/Resources"
    printf '%s\n' '#!/bin/sh' 'echo "Erase Spike: no formatter installed; refusing to write" >&2' 'exit 1' \
        > "$bundle/Contents/Resources/newfs_erase_spike"
    chmod 755 "$bundle/Contents/Resources/newfs_erase_spike"
    plutil -lint "$plist"
done
