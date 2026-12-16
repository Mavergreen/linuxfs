#!/bin/sh
# For a fresh mavericks-vm CI guest only. Never runs diskutil erase or a real formatter.
set -eu
[ "$(sw_vers -productVersion)" = 10.9.5 ]
out="$PWD/erase-spike-out"
mkdir "$out"
work=$(mktemp -d /var/tmp/erase-registration.XXXXXX)
sh erase-spike/stage.sh build/fs-bundles.sh "$work/bundles"
run_list() {
    /usr/sbin/diskutil listFilesystems > "$out/$1.txt"
    printf '\n=== %s ===\n' "$1"
    grep -F 'Erase Spike' "$out/$1.txt" || :
}
register() {
    dir=$1
    [ -d "$dir" ]
    for bundle in "$work/bundles/"*.fs; do
        dest="$dir/${bundle##*/}"
        [ ! -e "$dest" ] && [ ! -L "$dest" ] || exit 1
        sudo -n /usr/bin/ditto "$bundle" "$dest"
        sudo -n /usr/sbin/chown -R root:wheel "$dest"
    done
}
sw_vers
run_list baseline
register /Library/Filesystems
run_list library
if ! grep -q 'EraseSpike-ext4' "$out/library.txt" || ! grep -q 'EraseSpike-ntfs' "$out/library.txt"; then
    # No duplicate personalities: move only the two paths this run just created.
    for bundle in "$work/bundles/"*.fs; do
        name=${bundle##*/}
        [ ! -e "/System/Library/Filesystems/$name" ] && [ ! -L "/System/Library/Filesystems/$name" ] || exit 1
        sudo -n /bin/mv "/Library/Filesystems/$name" "/System/Library/Filesystems/$name"
    done
    run_list system-library
fi

# Create and mount only a new image, so Disk Utility has a distinct volume to show.
image="$work/EraseSpikeControl.dmg"
/usr/bin/hdiutil create -size 128m -fs HFS+ -volname EraseSpikeControl "$image" > "$out/image-create.txt"
/usr/bin/hdiutil attach "$image" > "$out/image-attach.txt"
aqua=/usr/local/bin/guest-macosx-aqua
"$aqua" /usr/bin/open -a '/Applications/Utilities/Disk Utility.app'
sleep 5
"$aqua" /usr/sbin/screencapture -x "$out/disk-utility.png"
# Log the control tree to guide a subsequent UI pass. No buttons are clicked.
"$aqua" /usr/bin/osascript -e 'with timeout of 15 seconds' \
    -e 'tell application "System Events" to tell process "Disk Utility" to get entire contents of window 1' \
    -e 'end timeout' > "$out/disk-utility-controls.txt" 2>&1 || :
device=$(awk 'NR == 1 && $1 ~ /^\/dev\/disk[0-9]+$/ { print $1 }' "$out/image-attach.txt")
[ -n "$device" ] && /usr/bin/hdiutil detach "$device" > "$out/image-detach.txt"
