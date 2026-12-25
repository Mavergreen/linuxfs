#!/bin/sh
# platform: macOS-only -- guest-only: run on a disposable 10.9 guest (hdiutil, installer), by every on-mavericks.yml job that
#           installs linuxfs, whose preinstall refuses a volume without MIP (packaging/preflight-hook)
#   usage: mip-install.sh DMG
#          Run as a user who can sudo without a password. It rm -rf's and reuses the fixed mount point /private/tmp/mip-mnt,
#          installs MIP.pkg from DMG (tests/lib/mip-fetch.sh) on /, then checks /usr/share/mip/loader.dylib is there; exits
#          nonzero, saying why, otherwise.
set -u
[ "$#" -eq 1 ] || { echo "usage: mip-install.sh DMG" >&2; exit 2; }
mnt=/private/tmp/mip-mnt
rm -rf "$mnt" && mkdir -p "$mnt" || exit 1
rc=0
if hdiutil attach -nobrowse -readonly -mountpoint "$mnt" "$1"; then
  sudo installer -pkg "$mnt/MIP.pkg" -target / || rc=$?
  hdiutil detach "$mnt" || hdiutil detach -force "$mnt" || true
else
  rc=$?
fi
rmdir "$mnt" 2>/dev/null || true
[ "$rc" -eq 0 ] || { echo "MIP.pkg installation failed ($rc)"; exit 1; }
test -f /usr/share/mip/loader.dylib || { echo "MIP loader missing at /usr/share/mip/loader.dylib"; exit 1; }
