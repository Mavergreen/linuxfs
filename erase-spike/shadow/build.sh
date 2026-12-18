#!/bin/sh
set -eu
bin=$1
sdk=$2
archive=$3
out=$4
src=$PWD
work=$(mktemp -d)
echo "df5ab804fcb36e291c42ad8361f801ad1e10241b43bd304fe50ce3df9e7e3da1  $archive" | sha256sum -c -
cd "$work"
tar xf "$archive" --strip-components=1
patch -s --fuzz=0 -p1 < "$src/shadow/darwin.patch"
cp "$src/shadow/config.h" "$src/shadow/btrfs-darwin-abi.h" include/
cp "$src/shadow/shadow.h" .
python3 "$src/shadow/scout-btrfs-file-tree.py"
cc="$bin/clang --target=x86_64-apple-macos10.9 -isysroot $sdk"
objects=$(cat "$src/shadow/objects")
make -s -j4 -f "$src/shadow/build.mk" CC="$cc" $objects
"$bin/llvm-nm" -u $objects > imports
grep -E '^_(p?writev?|syscall|dlopen|pread|ftruncate|fsync|ioctl|mmap|scout_[a-z]+)([$].*)?$' imports | sort -u
if grep -E '^_(p?writev?|syscall|dlopen|pread|ftruncate|fsync|ioctl|mmap)([$].*)?$' imports; then exit 1; fi
for symbol in dup pread pwrite fsync; do grep -Fx "_scout_$symbol" imports >/dev/null; done
$cc -std=gnu11 -Wall -Wextra -Werror -DBTRFS_DRY -c "$src/shadow/shadow.c" -o adapter.o
$cc -fuse-ld=lld -std=gnu11 -Wall -Wextra -Werror -DBTRFS_DRY "$src/btrfs-dry.c" \
    "$src/btrfs-device-content.c" "$src/media.c" "$src/media-darwin.c" "$src/media-gpt.c" \
    adapter.o $objects -Wl,-dead_strip -Wl,-dead_strip_dylibs -lz -lpthread \
    -framework IOKit -framework CoreFoundation -o "$out/btrfs-dry"
"$bin/llvm-nm" -u "$out/btrfs-dry" > "$out/btrfs-dry-imports.txt"
"$bin/llvm-otool" -tvV "$out/btrfs-dry" | awk '/^[^0]/ && /:$/ { f=$0 } /symbol stub for: _(pread|pwrite|fsync|write|open|close|ftruncate|fcntl|ioctl|read|lseek|syscall|dlopen)$/ {print f,$0}' > "$out/calls.txt"
awk '{print $1, $NF}' "$out/calls.txt" | LC_ALL=C sort > callers
diff -u "$src/shadow/callers" callers
