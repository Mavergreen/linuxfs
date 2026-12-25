#!/bin/sh
# platform: host-agnostic
#   usage: build-mip.sh OUT_BUNDLE
#          Builds LinuxFSDiskUtility.bundle (MIP bundle for com.apple.DiskUtility)
#          targeting x86_64 Mac OS X 10.9 with clang22 and the pinned 10.9 SDK.
set -eu
[ "$#" -eq 1 ] || { echo 'usage: build-mip.sh OUT_BUNDLE' >&2; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT="${REPO_ROOT:-$(cd "$HERE/.." && pwd)}"
export REPO_ROOT
. "$REPO_ROOT/build/msc.sh"

OUT=$1
case "$OUT" in /*) ;; *) OUT="$(pwd)/$OUT" ;; esac
[ "$OUT" = / ] || OUT=${OUT%/}
OUT_DIR=$(dirname "$OUT")
mkdir -p "$OUT_DIR"

CL=$(sh "$SHIPYARD_SCRIPTS/fetch_clang22.sh" "$REPO_ROOT/components/clang22") || { echo 'build-mip.sh: no clang22' >&2; exit 1; }
SDK=$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh") || { echo 'build-mip.sh: no 10.9 SDK' >&2; exit 1; }

OLD=
TMP=$(mktemp -d "$OUT_DIR/.mip-diskutility.XXXXXX")
trap 'if [ -n "$OLD" ] && [ ! -e "$OUT" ] && { [ -L "$OLD" ] || [ -e "$OLD" ]; }; then mv "$OLD" "$OUT"; fi; rm -rf "$TMP"; [ -z "$OLD" ] || rm -rf "$OLD"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$TMP/Contents/MacOS"
"$CL/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$SDK" -fuse-ld=lld \
    -O2 -Wall -Wextra -Werror -fno-objc-arc \
    -bundle -framework CoreFoundation -framework Foundation -lobjc \
    "$REPO_ROOT/tools/mip-diskutility/LinuxFSDiskUtility.m" "$REPO_ROOT/tools/fsrules.c" \
    -o "$TMP/Contents/MacOS/LinuxFSDiskUtility"

cp "$REPO_ROOT/tools/mip-diskutility/Info.plist" "$TMP/Contents/Info.plist"
chmod 755 "$TMP" "$TMP/Contents" "$TMP/Contents/MacOS" "$TMP/Contents/MacOS/LinuxFSDiskUtility"
chmod 644 "$TMP/Contents/Info.plist"

[ -f "$TMP/Contents/MacOS/LinuxFSDiskUtility" ] && [ -f "$TMP/Contents/Info.plist" ]
if [ -e "$OUT" ] || [ -L "$OUT" ]; then
    OLD="$TMP.old"
    mv "$OUT" "$OLD"
fi
mv "$TMP" "$OUT"
if [ -n "$OLD" ]; then
    rm -rf "$OLD"
    OLD=
fi
trap - EXIT INT TERM
