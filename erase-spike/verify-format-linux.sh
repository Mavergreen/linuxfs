#!/bin/sh
set -eu
[ "$#" -eq 3 ] && [ -f "$2" ] || exit 2
fs=$1 img=$2 mode=$3
case "$mode" in raw|roundtrip) ;; *) exit 2 ;; esac
[ "$(blkid -p -s TYPE -o value "$img")" = "$fs" ]
[ "$(blkid -p -s LABEL -o value "$img")" = SPIKETEST ]
case "$fs" in
  ext4)
    e2fsck -fn "$img"
    [ "$mode" = raw ] || data=$(debugfs -R 'cat /erase-check' "$img") ;;
  ntfs)
    ntfsfix -n "$img"
    [ "$mode" = raw ] || data=$(ntfscat "$img" /erase-check) ;;
  *) exit 2 ;;
esac
[ "$mode" = raw ] || [ "$data" = LINUXFS-ERASE ]
printf '%s\n' "$fs: Linux filesystem/label checks passed ($mode)"
