#!/bin/sh
set -eu
[ "$#" -eq 3 ] && [ -f "$3" ] || exit 2
mode=$1 phase=$2 img=$3
[ "$(blkid -p -s TYPE -o value "$img")" = "$mode" ]
[ "$(blkid -p -s LABEL -o value "$img")" = SPIKETEST ]
[ -n "$(blkid -p -s UUID -o value "$img")" ]
pre=$(sha256sum "$img")
case "$mode" in
    ext4)
        e2fsck -fn "$img"
        if [ "$phase" = after ]; then
            [ "$(debugfs -R 'cat /erase-check' "$img")" = LINUXFS-ERASE ]
        fi ;;
    ntfs)
        ntfsfix -n "$img"
        if [ "$phase" = after ]; then
            [ "$(ntfscat "$img" /erase-check)" = LINUXFS-ERASE ]
        fi ;;
    btrfs)
        [ "$(stat -c %s "$img")" = 268394496 ]
        btrfs check --readonly "$img"
        btrfs check --readonly --super 1 "$img"
        if [ "$phase" = after ]; then
            dst=$(mktemp -d)
            btrfs restore "$img" "$dst"
            printf '%s\n' LINUXFS-ERASE | cmp - "$dst/erase-check"
        fi ;;
    f2fs)
        sh erase-spike/disk-utility-check-f2fs.sh "$img" ;;
    *) exit 2 ;;
esac
[ "$pre" = "$(sha256sum "$img")" ]
printf '%s\n' "$mode $phase Linux checks passed without changing the image"
