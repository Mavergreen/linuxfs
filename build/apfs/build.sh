#!/bin/sh
# Build a single-device generator for the bundled writer. No upstream CLI.
set -eu
[ "$#" = 4 ] || exit 2
bin=$1 sdk=$2 archive=$3 out=$4
here=$(cd "$(dirname "$0")" && pwd)
. "$here/../../components/apfsprogs/version"
printf '%s  %s\n' "$TARBALL_SHA256" "$archive" | sha256sum -c -
mkdir "$out/apfs-src"
tar xf "$archive" --strip-components=1 -C "$out/apfs-src"
cd "$out/apfs-src"
patch --fuzz=0 -p1 < "$here/generator.patch"
printf '#define GIT_COMMIT "%.8s"\n' "$DIGEST" > mkapfs/version.h
# The archive is private to this build. Only use the upstream constructors
# and their checksum and geometry helpers.
compile() {
    "$bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$sdk" \
        -std=gnu11 -O2 -fno-strict-aliasing -Wall -Wno-address-of-packed-member \
        -Iinclude -Imkapfs -c "$@"
}
for unit in mkapfs/btree mkapfs/dir mkapfs/object mkapfs/spaceman mkapfs/super lib/checksum lib/parameters; do
    compile "$unit.c"
done
compile -Wextra -Werror "$here/generator.c"
"$bin/llvm-ar" rcs ../apfs.a btree.o dir.o object.o spaceman.o super.o checksum.o parameters.o generator.o
