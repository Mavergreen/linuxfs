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
for p in /usr/local/mavergreen/linuxfs /System/Library/Filesystems/macfuse_ext4.fs /System/Library/Filesystems/macfuse_ntfs.fs /System/Library/Filesystems/macfuse_f2fs.fs /System/Library/Filesystems/macfuse_btrfs.fs /System/Library/Filesystems/macfuse_apfs.fs; do
    [ ! -e "$p" ] && [ ! -L "$p" ] || { echo "unexpected pre-existing linuxfs path: $p" >&2; exit 1; }
done
(
    cd dist
    /usr/bin/shasum -a 256 -c SHA256SUMS
    case "$LINUXFS_INSTALL_MODE" in
      upgrade)
        old=6.18.0.20261205-mavericks.8
        printf '%s  %s\n' df56935b84a3e7b38a8ee9e0ecc27f39be079499b0242336990a2b68efafa93e "linuxfs-$old.pkg" | /usr/bin/shasum -a 256 -c -
        sudo -n /usr/sbin/installer -pkg "linuxfs-$old.pkg" -target /
        /usr/sbin/pkgutil --pkg-info "$id" | /usr/bin/grep -Fx "version: $old"
        /usr/sbin/diskutil listFilesystems > ../erase-spike-out/baseline-formats.txt
        if grep -E '(Linux (btrfs|ext4|F2FS)|Windows NTFS|APFS) \(linuxfs\)' ../erase-spike-out/baseline-formats.txt; then exit 1; fi ;;
      clean) ;;
      *) exit 2 ;;
    esac
    sudo -n /usr/sbin/installer -pkg "linuxfs-$version.pkg" -target /
)
receipt=$(/usr/sbin/pkgutil --pkg-info "$id")
printf '%s\n' "$receipt"
[ "$(printf '%s\n' "$receipt" | /usr/bin/awk '/^version: / {print $2}')" = "$version" ]
/usr/sbin/pkgutil --files "$id" | /usr/bin/grep -E '/(mke2fs|mkntfs|mkfs\.f2fs|newfs_linuxfs_(ext4|ntfs|f2fs))$'

resources=/System/Library/Filesystems/macfuse_btrfs.fs/Contents/Resources
for name in mkfs.btrfs newfs_linuxfs_btrfs; do
    [ -x "$resources/$name" ]
    /usr/sbin/pkgutil --files "$id" | grep -Fx "${resources#/}/$name"
done
[ -s "$resources/btrfs-progs-COPYING" ]
/usr/sbin/diskutil listFilesystems > erase-spike-out/candidate-formats.txt
if [ "$LINUXFS_GUI_ERASE_MODE" = apfs ]; then
    resources=/System/Library/Filesystems/macfuse_apfs.fs/Contents/Resources
    for name in mkapfs newfs_linuxfs_apfs; do
        [ -x "$resources/$name" ]
        /usr/sbin/pkgutil --files "$id" | grep -Fx "${resources#/}/$name"
    done
    [ -s "$resources/apfsprogs-COPYING" ]
    grep -F 'APFS (linuxfs)' erase-spike-out/candidate-formats.txt
fi
for format in 'Linux ext4 (linuxfs)' 'Linux F2FS (linuxfs)' 'Windows NTFS (linuxfs)' 'Linux btrfs (linuxfs)'; do
    grep -F "$format" erase-spike-out/candidate-formats.txt
done
/usr/local/mavergreen/linuxfs/bin/linuxfs prefs > erase-spike-out/prefs.txt
for name in NTFSTakeover APFSWrite; do
    awk -v name="$name" '$1==name && $2=="off" {ok=1} END {exit !ok}' erase-spike-out/prefs.txt
done
