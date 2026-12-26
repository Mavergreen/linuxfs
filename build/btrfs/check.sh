#!/bin/sh
# platform: host-agnostic -- runs inside the Linux build container
#   usage: check.sh CLANG_BIN SDK ARCHIVE WORK OUT
#          Builds `btrfs check` from the pinned btrfs-progs ARCHIVE for 10.9 into OUT/btrfs: the darwin.patch tree, narrowed as
#          shadow/scout-btrfs-file-tree.py narrows its common/ files, with check-darwin.c for the Linux-only rest and WORK's media
#          objects (build-formatters.sh's) behind every device open.
set -eu
[ "$#" = 5 ] || exit 2
bin=$1 sdk=$2 archive=$3 work=$4 out=$5
here=$(cd "$(dirname "$0")" && pwd)
src=$work/btrfs-check-src
mkdir "$src"
echo "df5ab804fcb36e291c42ad8361f801ad1e10241b43bd304fe50ce3df9e7e3da1  $archive" | sha256sum -c -
tar xf "$archive" --strip-components=1 -C "$src"
cd "$src"
patch -s --fuzz=0 -p1 < "$here/shadow/darwin.patch"
cp "$here/shadow/config.h" "$here/shadow/btrfs-darwin-abi.h" include/
python3 -I "$here/check-narrow.py" "$here/shadow/scout-btrfs-file-tree.py"
cc="$bin/clang --target=x86_64-apple-macos10.9 -isysroot $sdk"
flags="-include include/config.h -DBTRFS_FLAT_INCLUDES -D_XOPEN_SOURCE=700 -D_DARWIN_C_SOURCE"
objs="$(grep -v '^mkfs/' "$here/shadow/objects") check/main.o check/mode-common.o check/mode-lowmem.o check/qgroup-verify.o check/repair.o common/clear-cache.o common/help.o common/parse-utils.o"
make -s -j4 -f "$here/shadow/build.mk" CC="$cc" CFLAGS="-O2 -std=gnu11 $flags -fno-strict-aliasing -I. -I./include -DCRYPTOPROVIDER_BUILTIN=1 -DCOMPRESSION_LZO=0 -DCOMPRESSION_ZSTD=0 -include $here/check-darwin.h" kernel-shared/disk-io.o kernel-shared/volumes.o kernel-shared/extent_io.o
make -s -j4 -f "$here/shadow/build.mk" CC="$cc" $objs
$cc -O2 -std=gnu11 $flags -Wall -Werror -I. -I./include -I"$work" -c "$here/check-darwin.c" -o check-darwin.o
$cc -O2 -std=gnu11 $flags -Wall -Werror -I. -I./include -c "$here/check-main.c" -o check-main.o
$cc -fuse-ld=lld check-main.o check-darwin.o $objs "$work/media.o" "$work/media-gpt.o" "$work/media-darwin.o" "$work/wipe.o" \
    -framework IOKit -framework CoreFoundation -lz -lpthread -o "$out/btrfs"
