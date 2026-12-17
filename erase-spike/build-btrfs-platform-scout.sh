#!/bin/sh
set -eu
[ "$#" -eq 1 ] || exit 2
root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/build/msc.sh"
mkdir -p "$1"
out=$(cd "$1" && pwd)
cl=$(sh "$SHIPYARD_SCRIPTS/fetch_clang22.sh" "$root/components/clang22")
sdk=$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")
"$cl/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$sdk" -fuse-ld=lld -std=gnu11 -Wall -Wextra -Werror \
    "$root/erase-spike/btrfs-platform-probe.c" -o "$out/btrfs-platform-probe"
"$cl/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$sdk" -fuse-ld=lld -std=gnu11 -Wall -Wextra -Werror \
    "$root/erase-spike/btrfs-platform-overlap.c" -framework IOKit -framework CoreFoundation -o "$out/btrfs-platform-overlap"
"$cl/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$sdk" -fuse-ld=lld -std=gnu11 -Wall -Wextra -Werror \
    "$root/erase-spike/btrfs-platform-guard.c" "$root/erase-spike/media.c" "$root/erase-spike/media-gpt.c" "$root/erase-spike/media-darwin.c" \
    -framework IOKit -framework CoreFoundation -o "$out/btrfs-platform-guard"
"$cl/bin/llvm-otool" -L "$out/btrfs-platform-probe"
"$cl/bin/llvm-otool" -l "$out/btrfs-platform-probe" | grep -A4 LC_VERSION_MIN_MACOSX
