#!/bin/sh
# platform: fetch runs on the Linux runner (sha256sum); install runs on a disposable 10.9 guest (hdiutil, installer), for every
#           on-mavericks.yml job that installs linuxfs, whose preinstall refuses a volume without MIP (packaging/preflight-hook)
#   usage: mip.sh fetch DMG
#          Downloads the pinned MIP.dmg to DMG and checks its sha256; exits nonzero on a mismatch.
#          mip.sh install DMG
#          Run as a user who can sudo without a password. Installs MIP.pkg from DMG on /, then checks
#          /usr/share/mip/loader.dylib is there; exits nonzero, saying why, otherwise.
# spec: Mavergreen/mavericksforever-mirror mip-2026.11.25-7c5fc4cfb073 -- mirrored MIP.dmg (matching Wowfunhappy/MIP commit
#       81cedfbc20caafd7315ef3fd52355a475caf30a6; upstream has no releases or tags) so the guest installs MIP cleanly without Xcode.
set -u
url=https://github.com/Mavergreen/mavericksforever-mirror/releases/download/mip-2026.11.25-7c5fc4cfb073/MIP.dmg
sha=7c5fc4cfb073b1f47e0ffdcbbebec76c56a87145f3bda6b895b3585a450bce7a
[ "$#" -eq 2 ] || { echo "usage: mip.sh fetch|install DMG" >&2; exit 2; }
case "$1" in
  fetch)
    . "$SHIPYARD_SCRIPTS/mavericks_fetch.sh"
    shipyard_curl "$url" "$2" || exit 1
    echo "$sha  $2" | sha256sum -c - || exit 1 ;;
  install)
    mnt=/private/tmp/mip-mnt
    rm -rf "$mnt" && mkdir -p "$mnt" || exit 1
    rc=0
    if hdiutil attach -nobrowse -readonly -mountpoint "$mnt" "$2"; then
      sudo installer -pkg "$mnt/MIP.pkg" -target / || rc=$?
      hdiutil detach "$mnt" || hdiutil detach -force "$mnt" || true
    else
      rc=$?
    fi
    rmdir "$mnt" 2>/dev/null || true
    [ "$rc" -eq 0 ] || { echo "MIP.pkg installation failed ($rc)"; exit 1; }
    test -f /usr/share/mip/loader.dylib || { echo "MIP loader missing at /usr/share/mip/loader.dylib"; exit 1; } ;;
  *) echo "usage: mip.sh fetch|install DMG" >&2; exit 2 ;;
esac
