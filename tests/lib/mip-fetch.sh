#!/bin/sh
# platform: host-agnostic -- the on-mavericks.yml jobs run it on the runner; the guest installs what it fetched (tests/lib/mip-install.sh)
#   usage: mip-fetch.sh DMG
#          Downloads the pinned MIP.dmg to DMG and checks its sha256; exits nonzero, saying why, on a mismatch.
# spec: Mavergreen/mavericksforever-mirror mip-2026.11.25-7c5fc4cfb073 -- mirrored MIP.dmg (matching Wowfunhappy/MIP commit
#       81cedfbc20caafd7315ef3fd52355a475caf30a6; upstream has no releases or tags) so the guest installs MIP cleanly without Xcode.
set -u
[ "$#" -eq 1 ] || { echo "usage: mip-fetch.sh DMG" >&2; exit 2; }
sha=7c5fc4cfb073b1f47e0ffdcbbebec76c56a87145f3bda6b895b3585a450bce7a
. "$SHIPYARD_SCRIPTS/mavericks_fetch.sh"
shipyard_curl "https://github.com/Mavergreen/mavericksforever-mirror/releases/download/mip-2026.11.25-7c5fc4cfb073/MIP.dmg" "$1" || exit 1
if command -v sha256sum > /dev/null 2>&1; then got=$(sha256sum < "$1"); else got=$(shasum -a 256 < "$1"); fi
[ "${got%% *}" = "$sha" ] || { echo "mip-fetch.sh: $1 has sha256 ${got%% *}, not $sha" >&2; exit 1; }
