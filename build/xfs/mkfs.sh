#!/bin/sh
# platform: host-agnostic -- runs inside the Linux build container
#   usage: mkfs.sh CLANG_BIN SDK ARCHIVE WORK OUT
#          Builds mkfs.xfs from the pinned xfsprogs ARCHIVE for 10.9 into OUT, with mkfs.patch, xfs-darwin.h included first in every
#          source, and linked with xfs-darwin.c and WORK's media objects (build-formatters.sh's, and media-darwin.h beside them).
set -eu
[ "$#" = 5 ] || exit 2
bin=$1 sdk=$2 archive=$3 work=$4 out=$5
here=$(cd "$(dirname "$0")" && pwd)
. "$here/../../components/xfsprogs/version"
printf '%s  %s\n' "$TARBALL_SHA256" "$archive" | sha256sum -c -
src=$work/xfs-src
mkdir "$src"
tar xf "$archive" --strip-components=1 -C "$src"
cd "$src"
patch --fuzz=0 -p1 < "$here/mkfs.patch"
# spec: build/xfs/xfs-darwin.h -- what these Linux, liburcu, inih and libblkid headers declare that mkfs.xfs uses is there
for h in asm/types.h blkid/blkid.h endian.h ini.h linux/blkzoned.h linux/falloc.h linux/fs.h linux/magic.h linux/stat.h linux/xattr.h malloc.h \
    mntent.h sys/random.h sys/sysmacros.h sys/vfs.h urcu.h urcu/uatomic.h; do
    mkdir -p "stub/$(dirname "$h")"
    : > "stub/$h"
done
# spec: xfsprogs include/Makefile and libxfs/Makefile PKGHFILES -- the headers installed as <xfs/...>
ln -s . include/xfs
for h in xfs_fs.h xfs_types.h xfs_da_format.h xfs_format.h xfs_log_format.h; do ln -s "../libxfs/$h" "include/$h"; done
cc -o gen_crc32table libfrog/gen_crc32table.c
./gen_crc32table > libfrog/crc32table.h
cc="$bin/clang --target=x86_64-apple-macos10.9 -isysroot $sdk -std=gnu11 -O2"
objs=
for c in mkfs/xfs_mkfs.c mkfs/proto.c libxfs/*.c \
    libfrog/convert.c libfrog/crc32.c libfrog/fsgeom.c libfrog/fsproperties.c libfrog/list_sort.c libfrog/radix-tree.c \
    libfrog/randbytes.c libfrog/util.c libfrog/zones.c; do
    case $c in libxfs/ioctl_c_dummy.c|libxfs/xfile.c|libxfs/xfblob.c|libxfs/listxattr.c) continue ;; esac
    o=$(printf '%s' "$c" | tr / _).o
    # spec: xfsprogs include/builddefs.in GCCFLAGS and PCFLAGS, and its default DEBUG=-DNDEBUG
    $cc -funsigned-char -fno-strict-aliasing -Wall -Wno-address-of-packed-member -DNDEBUG -D_GNU_SOURCE \
        "-DVERSION=\"$VERSION\"" '-DPACKAGE="xfsprogs"' '-DLOCALEDIR="/var/empty"' \
        -include "$here/xfs-darwin.h" -Istub -Iinclude -Ilibxfs -Ilibxfs/stubs -I. -c "$c" -o "$o"
    objs="$objs $o"
done
$cc -Wall -Wextra -Werror -I"$work" -I"$here" -c "$here/xfs-darwin.c" -o xfs-darwin.o
$cc -fuse-ld=lld -Wl,-dead_strip $objs xfs-darwin.o "$work/media.o" "$work/media-gpt.o" "$work/media-darwin.o" "$work/wipe.o" \
    -framework IOKit -framework CoreFoundation -o "$out/mkfs.xfs"
