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
    "$root/erase-spike/btrfs-ahci.c" "$root/erase-spike/btrfs-device-content.c" -framework IOKit -o "$out/btrfs-ahci"
"$cl/bin/llvm-otool" -L "$out/btrfs-ahci"
"$cl/bin/llvm-nm" --undefined-only "$out/btrfs-ahci" > "$out/btrfs-ahci-imports.txt"
if grep -E '_(pwrite|write|truncate|ftruncate|system|exec[a-z]*)$' "$out/btrfs-ahci-imports.txt"; then
    printf '%s\n' 'unexpected mutation/process import in read-only probe' >&2
    exit 1
fi
