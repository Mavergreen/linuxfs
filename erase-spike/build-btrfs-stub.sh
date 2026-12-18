#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$1"
out=$(cd "$1" && pwd)
. "$root/build/msc.sh"
cl=$(sh "$SHIPYARD_SCRIPTS/fetch_clang22.sh" "$root/components/clang22")
sdk=$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")
cd "$root/erase-spike"
# Reuse the fd-to-media checks through same_node. Exclude all writer code.
sed '/^static int raw_media_name/,$d' media-darwin.c > "$out/stub-extent.inc"
"$cl/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$sdk" -fuse-ld=lld \
    -O2 -std=gnu11 -Wall -Wextra -Werror -Wno-unused-function -I. -I"$out" \
    btrfs-stub.c media-gpt.c -lz -framework IOKit -framework CoreFoundation -o "$out/observe"
"$cl/bin/llvm-nm" -u "$out/observe" > "$out/observe-imports.txt"
if grep -E '_(p?writev?|truncate|ftruncate|fsync|mmap|system|exec[a-z]*)([$].*)?$' "$out/observe-imports.txt"; then
    exit 1
fi
