#!/bin/sh
# platform: host-agnostic -- runs inside the Linux build container
#   usage: apfsck.sh CLANG_BIN SDK ARCHIVE WORK OUT
#          Builds apfsck from the pinned apfsprogs ARCHIVE for 10.9 into OUT, with apfsck.patch, apfsck-darwin.h included first in every source
#          and linked with apfsck-darwin.c and WORK's media objects (build-formatters.sh's, and media-darwin.h beside them).
set -eu
[ "$#" = 5 ] || exit 2
bin=$1 sdk=$2 archive=$3 work=$4 out=$5
here=$(cd "$(dirname "$0")" && pwd)
. "$here/../../components/apfsprogs/version"
printf '%s  %s\n' "$TARBALL_SHA256" "$archive" | sha256sum -c -
src=$work/apfsck-src
mkdir "$src"
tar xf "$archive" --strip-components=1 -C "$src"
cd "$src"
patch --fuzz=0 -p1 < "$here/generator.patch"
patch --fuzz=0 -p1 < "$here/apfsck.patch"
mkdir -p stub/linux
: > stub/linux/fs.h
printf '#define GIT_COMMIT "%.8s"\n' "$DIGEST" > apfsck/version.h
cc="$bin/clang --target=x86_64-apple-macos10.9 -isysroot $sdk -std=gnu11 -O2 -fno-strict-aliasing -Wall -Wno-address-of-packed-member"
objs=
for c in apfsck/*.c lib/*.c lib/zlib_inflate/*.c; do
    o=$(printf '%s' "$c" | tr / _).o
    $cc -include "$here/apfsck-darwin.h" -Iinclude -Istub -Iapfsck -c "$c" -o "$o"
    objs="$objs $o"
done
$cc -Wextra -Werror -I"$work" -c "$here/apfsck-darwin.c" -o apfsck-darwin.o
$cc -fuse-ld=lld $objs apfsck-darwin.o "$work/media.o" "$work/media-gpt.o" "$work/media-darwin.o" "$work/wipe.o" \
    -framework IOKit -framework CoreFoundation -o "$out/apfsck"
