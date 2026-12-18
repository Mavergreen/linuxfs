#!/bin/sh
set -eu
[ "$#" -eq 1 ] || exit 2
root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/build/msc.sh"
mkdir -p "$1"
out=$(cd "$1" && pwd)
cl=$(sh "$SHIPYARD_SCRIPTS/fetch_clang22.sh" "$root/components/clang22")
sdk=$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")
cd "$root/erase-spike"
"$cl/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$sdk" -fuse-ld=lld -std=gnu11 -Wall -Wextra -Werror \
    -DBTRFS_DRY btrfs-dry.c btrfs-device-content.c media.c media-darwin.c media-gpt.c \
    -framework IOKit -framework CoreFoundation -o "$out/btrfs-dry"
"$cl/bin/llvm-otool" -L "$out/btrfs-dry"
"$cl/bin/llvm-nm" --undefined-only "$out/btrfs-dry" > "$out/btrfs-dry-imports.txt"
if grep -E '_(p?writev?|truncate|ftruncate|system|exec[a-z]*|mmap|fsync)([$].*)?$' "$out/btrfs-dry-imports.txt"; then
    echo 'unexpected mutation/process import in dry probe' >&2
    exit 1
fi
