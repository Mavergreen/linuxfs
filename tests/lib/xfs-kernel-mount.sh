#!/bin/sh
# platform: host-agnostic -- runs on Linux, and elsewhere exits 77
#   usage: xfs-kernel-mount.sh IMAGE
#          As root: mounts IMAGE, an XFS volume tests/erase-mavericks.sh made on the Mac, with this machine's own kernel, reads back the
#          file the Mac wrote (verify_mounted_fs's erase-check.txt), writes another, unmounts, and reads that one after a second mount.
set -eu
[ "$#" = 1 ] || { echo 'usage: xfs-kernel-mount.sh IMAGE' >&2; exit 2; }
[ "$(uname -s)" = Linux ] || { echo 'xfs-kernel-mount.sh: needs a Linux kernel' >&2; exit 77; }
m=$(mktemp -d "${TMPDIR:-/tmp}/xfs-kernel-mount.XXXXXX")
trap 'umount "$m" 2>/dev/null || :; rmdir "$m"' EXIT
mount -t xfs -o loop "$1" "$m"
grep '^erase-rw-xfs-' "$m/erase-check.txt" || { echo "the Mac's file is not there:"; ls -la "$m"; exit 1; }
echo from-linux > "$m/linux.txt"
umount "$m"
mount -t xfs -o loop,ro "$1" "$m"
[ "$(cat "$m/linux.txt")" = from-linux ]
umount "$m"
