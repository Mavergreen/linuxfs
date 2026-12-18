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
archive=$(mktemp)
curl --fail --location --retry 3 -o "$archive" https://www.kernel.org/pub/linux/kernel/people/kdave/btrfs-progs/btrfs-progs-v6.14.tar.xz
sh shadow/build.sh "$cl/bin" "$sdk" "$archive" "$out"
"$cl/bin/llvm-otool" -L "$out/btrfs-dry"
"$cl/bin/llvm-nm" --undefined-only "$out/btrfs-dry" > "$out/btrfs-dry-imports.txt"
if grep -E '_(p?writev?|aio_write|sendfile|truncate|ftruncate|system|exec[a-z]*|mmap|fsync)([$].*)?$' "$out/btrfs-dry-imports.txt"; then
    echo 'unexpected mutation/process import in dry probe' >&2
    exit 1
fi
