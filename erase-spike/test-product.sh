#!/bin/sh
set -eu
fs=${LINUXFS_ERASE_SPIKE_FORMAT:?missing format}
case "$fs" in
  ext4) binary=mke2fs; other='mke2fs.conf e2fsprogs-COPYING' ;;
  ntfs) binary=mkntfs; other='ntfs-3g-COPYING ntfs-3g-COPYING.LIB' ;;
  *) exit 2 ;;
esac
out=erase-spike-out
sudo -n -E /usr/bin/python -B -E erase-spike/image-device.py --check-guest
src="formatter-stage/System/Library/Filesystems/macfuse_$fs.fs/Contents"
dest="/System/Library/Filesystems/macfuse_$fs.fs/Contents"
[ -f "$dest/Info.plist" ]
# The mount/probe helpers are from the baseline package. Replace only the staged format payload.
sudo -n /usr/bin/install -o root -g wheel -m 644 "$src/Info.plist" "$dest/Info.plist"
for f in "$binary" "newfs_linuxfs_$fs"; do
    sudo -n /usr/bin/install -o root -g wheel -m 755 "$src/Resources/$f" "$dest/Resources/$f"
done
for f in $other; do
    sudo -n /usr/bin/install -o root -g wheel -m 644 "$src/Resources/$f" "$dest/Resources/$f"
done
"$dest/Resources/$binary" -V
/usr/sbin/diskutil listFilesystems
sudo -n -E /usr/bin/python -B -E erase-spike/test-product-erase.py "$fs"

L=/usr/local/mavergreen/linuxfs/bin/linuxfs
img="$PWD/$out/$fs.img"
gzip -c "$img" > "$out/$fs.raw.img.gz"
point=$(mktemp -d /var/tmp/linuxfs-formatted.XXXXXX)
point=$(cd "$point" && pwd -P)
underlying=$(/usr/bin/stat -f %d "$point")
SETTLE_NOTES="$PWD/$out/settle.txt"
. tests/lib/settle.sh
"$L" mount "$img" "$point"
(
    # Pin the mounted directory itself, not a pathname that could fall through
    # to the underlying boot volume if the mount disappears before open().
    cd "$point"
    [ "$(/usr/bin/stat -f %d .)" != "$underlying" ]
    printf '%s\n' LINUXFS-ERASE > erase-check
)
settle "$point"
"$L" unmount "$point"
"$L" mount "$img" "$point"
(
    cd "$point"
    [ "$(/usr/bin/stat -f %d .)" != "$underlying" ]
    [ "$(cat erase-check)" = LINUXFS-ERASE ]
)
settle "$point"
"$L" unmount "$point"
gzip "$img"
printf '%s\n' 'linuxfs remount and write/read passed'
