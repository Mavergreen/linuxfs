#!/bin/sh
# platform: host-agnostic -- runs inside the Linux build container
set -eu
bin=$1
sdk=$2
archive=$3
out=$4
src=$PWD
work=$(mktemp -d "${TMPDIR:-/tmp}/linuxfs-format.XXXXXX")
trap 'rm -rf "$work"' EXIT
case ${5:-} in
    '') extra= ;;
    --test-faults) extra=-DLINUXFS_BTRFS_TEST_FAULTS ;;
    *) exit 2 ;;
esac
echo "df5ab804fcb36e291c42ad8361f801ad1e10241b43bd304fe50ce3df9e7e3da1  $archive" | sha256sum -c -
cd "$work"
tar xf "$archive" --strip-components=1
patch -s --fuzz=0 -p1 < "$src/shadow/darwin.patch"
cp "$src/shadow/config.h" "$src/shadow/btrfs-darwin-abi.h" include/
cp "$src/shadow/shadow.h" "$src/shadow/capacity.h" .
python3 -I "$src/shadow/scout-btrfs-file-tree.py"
cc="$bin/clang --target=x86_64-apple-macos10.9 -isysroot $sdk"
objects=$(cat "$src/shadow/objects")
make -s -j4 -f "$src/shadow/build.mk" CC="$cc $extra" $objects
"$bin/llvm-nm" -u $objects > imports
grep -E '^_(p?writev?|syscall|dlopen|pread|ftruncate|fsync|ioctl|mmap|scout_[a-z]+)([$].*)?$' imports | sort -u
if grep -E '^_(p?writev?|syscall|dlopen|pread|ftruncate|fsync|ioctl|mmap)([$].*)?$' imports; then exit 1; fi
for symbol in dup pread pwrite fsync; do grep -Fx "_scout_$symbol" imports >/dev/null; done
"$bin/llvm-ar" rcs "$out/writer.a" $objects
