#!/bin/sh
set -eu
[ "$#" -eq 2 ] && [ -f "$2" ] || exit 2
fs=$1 img=$2
[ "$(blkid -p -s TYPE -o value "$img")" = "$fs" ]
[ "$(blkid -p -s LABEL -o value "$img")" = SPIKETEST ]
case "$fs" in
  ext4)
    e2fsck -fn "$img"
    data=$(debugfs -R 'cat /erase-check' "$img") ;;
  ntfs)
    ntfsfix -n "$img"
    data=$(ntfscat "$img" /erase-check) ;;
  *) exit 2 ;;
esac
[ "$data" = LINUXFS-ERASE ]
printf '%s\n' "$fs: Linux verified the filesystem, label and test file"
