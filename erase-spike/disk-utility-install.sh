#!/bin/sh
# Install the exact workflow artifact only in the attested fresh guest.
set -eu
version=${LINUXFS_GUI_PACKAGE_VERSION:?missing artifact version}
sudo -n -E /usr/bin/python -B -E erase-spike/disk-utility-identity.py
id=dev.mavergreen.linuxfs
if /usr/sbin/pkgutil --pkg-info "$id"; then
    echo 'guest already has a linuxfs receipt; refusing to test an upgrade' >&2
    exit 1
fi
for p in /usr/local/mavergreen/linuxfs /System/Library/Filesystems/macfuse_ext4.fs /System/Library/Filesystems/macfuse_ntfs.fs /System/Library/Filesystems/macfuse_f2fs.fs; do
    [ ! -e "$p" ] && [ ! -L "$p" ] || { echo "unexpected pre-existing linuxfs path: $p" >&2; exit 1; }
done
(
    cd dist
    /usr/bin/shasum -a 256 -c SHA256SUMS
    sudo -n /usr/sbin/installer -pkg "linuxfs-$version.pkg" -target /
)
receipt=$(/usr/sbin/pkgutil --pkg-info "$id")
printf '%s\n' "$receipt"
[ "$(printf '%s\n' "$receipt" | /usr/bin/awk '/^version: / {print $2}')" = "$version" ]
/usr/sbin/pkgutil --files "$id" | /usr/bin/grep -E '/(mke2fs|mkntfs|mkfs\.f2fs|newfs_linuxfs_(ext4|ntfs|f2fs))$'
