#!/bin/sh
# Round-trip a copy of the exported formatted slice with the installed linuxfs.
set -eu
out="$PWD/erase-spike-out"
mode=${LINUXFS_GUI_ERASE_MODE:?missing test format}
case "$mode" in ext4|ntfs|f2fs|btrfs) ;; *) exit 2 ;; esac
img="$out/$mode-roundtrip.img"
[ -f "$out/$mode.img.gz" ] && [ ! -e "$img" ] && [ ! -L "$img" ]
/usr/bin/gzip -dc "$out/$mode.img.gz" > "$img"
point=$(mktemp -d /var/tmp/linuxfs-erase-roundtrip.XXXXXX)
point=$(cd "$point" && pwd -P)
underlying=$(/usr/bin/stat -f %d "$point")
SETTLE_NOTES="$out/settle.txt"
. tests/lib/settle.sh
L=/usr/local/mavergreen/linuxfs/bin/linuxfs
require_unmounted() {
    for attempt in $(/usr/bin/jot 15); do
        if [ "$(/usr/bin/stat -f %d "$point")" = "$underlying" ]; then return 0; fi
        sleep 1
    done
    printf '%s\n' 'linuxfs unmount did not restore the underlying mountpoint' >&2
    return 1
}
"$L" mount "$img" "$point"
(
    cd "$point"
    [ "$(/usr/bin/stat -f %d .)" != "$underlying" ]
    [ ! -e previous.txt ] && [ ! -L previous.txt ] || exit 1
    printf '%s\n' LINUXFS-ERASE > erase-check
)
settle "$point"
"$L" unmount "$point"
require_unmounted
"$L" mount "$img" "$point"
(
    cd "$point"
    [ "$(/usr/bin/stat -f %d .)" != "$underlying" ]
    [ "$(cat erase-check)" = LINUXFS-ERASE ]
)
settle "$point"
"$L" unmount "$point"
require_unmounted
/usr/bin/gzip "$img"
printf '%s\n' "$mode linuxfs write/unmount/remount/read passed"
