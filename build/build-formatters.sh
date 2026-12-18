#!/bin/sh
# Build only the formatter executables and their bundled config/license files.
# Usage (Linux build container): sh build/build-formatters.sh OUT
set -eu
[ "$#" -eq 1 ] || { echo 'usage: build-formatters.sh OUT' >&2; exit 2; }
[ "$(uname -s)" = Linux ] || { echo 'build-formatters.sh: Linux host only' >&2; exit 77; }
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/build/msc.sh"
mkdir -p "$1"
OUT=$(cd "$1" && pwd)
CL=$(sh "$SHIPYARD_SCRIPTS/fetch_clang22.sh" "$ROOT/components/clang22")
SDK=$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")
CACHE=${MAVERICKS_SOURCE_CACHE:-$HOME/Library/Caches/mavericks-sources}
mkdir -p "$CACHE"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
JOBS=${FORMATTER_JOBS:-4}
TARGET=x86_64-apple-darwin13
BUILD=$(cc -dumpmachine)
fetch() {
    name=$1 url=$2 sha=$3
    cached="$CACHE/$name"
    if [ ! -f "$cached" ]; then
        tmp=$(mktemp "$CACHE/$name.XXXXXX")
        if curl -fsSL --retry 3 -o "$tmp" "$url" && printf '%s  %s\n' "$sha" "$tmp" | sha256sum -c - >&2; then
            mv "$tmp" "$cached"
        else
            rm -f "$tmp"
            return 1
        fi
    fi
    printf '%s  %s\n' "$sha" "$cached" | sha256sum -c - >&2
    printf '%s\n' "$cached"
}

. "$ROOT/components/e2fsprogs/version"
e2=$(fetch "e2fsprogs-$VERSION.tar.xz" "https://www.kernel.org/pub/linux/kernel/people/tytso/e2fsprogs/v$VERSION/e2fsprogs-$VERSION.tar.xz" "$TARBALL_SHA256")
. "$ROOT/components/ntfs-3g/version"
ntfs=$(fetch "ntfs-3g-$DIGEST.tar.gz" "https://codeload.github.com/tuxera/ntfs-3g/tar.gz/$DIGEST" "$TARBALL_SHA256")
. "$ROOT/components/f2fs-tools/version"
f2=$(fetch "f2fs-tools-$VERSION.tar.xz" "https://deb.debian.org/debian/pool/main/f/f2fs-tools/f2fs-tools_$VERSION.orig.tar.xz" "$TARBALL_SHA256")
mkdir "$WORK/e2" "$WORK/e2-build" "$WORK/ntfs" "$WORK/f2fs"
tar xf "$e2" -C "$WORK/e2" --strip-components=1
tar xf "$ntfs" -C "$WORK/ntfs" --strip-components=1
tar xf "$f2" -C "$WORK/f2fs" --strip-components=1

cat > "$WORK/darwin-cc" <<EOF
#!/bin/sh
exec "$CL/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$SDK" -fuse-ld=lld "\$@"
EOF
chmod 755 "$WORK/darwin-cc"
export CC="$WORK/darwin-cc" AR="$CL/bin/llvm-ar" RANLIB="$CL/bin/llvm-ranlib"
export NM="$CL/bin/llvm-nm" STRIP="$CL/bin/llvm-strip"
# Keep the shared guard in-process: each formatter writes through the fd
# it acquired, not through a second pathname open after a shell preflight.
for unit in media media-gpt media-darwin; do
    "$CC" -O2 -std=c99 -Wall -Wextra -Werror -Wno-unused-command-line-argument \
        -c "$ROOT/tools/$unit.c" -o "$WORK/$unit.o"
    cp "$ROOT/tools/$unit.h" "$WORK/"
done
export CFLAGS="-O2 -I$WORK -DLINUXFS_FORMATTER_MEDIA_GUARD"
export LDFLAGS="$WORK/media.o $WORK/media-gpt.o $WORK/media-darwin.o -framework IOKit -framework CoreFoundation"
# Find no host Linux libraries via pkg-config while cross-compiling.
export PKG_CONFIG=/bin/false
(
    cd "$WORK/e2"
    patch -p1 < "$ROOT/patches/formatters/e2fsprogs-media-guard.patch"
)
(
    cd "$WORK/e2-build"
    "$WORK/e2/configure" --build="$BUILD" --host="$TARGET" --disable-nls --disable-fuse2fs --without-libarchive
    make -j "$JOBS" libs
    make -j "$JOBS" -C misc mke2fs
)
(
    cd "$WORK/ntfs"
    patch -p1 < "$ROOT/patches/formatters/ntfs-3g-media-guard.patch"
    autoreconf -fi
    ./configure --build="$BUILD" --host="$TARGET" --disable-ntfs-3g --disable-shared --enable-static --disable-crypto
    make -j "$JOBS" -C libntfs-3g
    make -j "$JOBS" -C ntfsprogs mkntfs
)
(
    cd "$WORK/f2fs"
    patch -p1 < "$ROOT/patches/formatters/f2fs-darwin.patch"
    patch -p1 < "$ROOT/patches/formatters/f2fs-media-guard.patch"
    autoreconf -fi
    ./configure --build="$BUILD" --host="$TARGET" --disable-shared --enable-static \
        --without-blkid --without-lzo2 --without-lz4 --without-selinux
    make -j "$JOBS" -C lib
    make -j "$JOBS" -C mkfs mkfs.f2fs
)
install -m 755 "$WORK/e2-build/misc/mke2fs" "$WORK/ntfs/ntfsprogs/mkntfs" "$WORK/f2fs/mkfs/mkfs.f2fs" "$OUT/"
install -m 644 "$WORK/f2fs/COPYING" "$OUT/f2fs-tools-COPYING"
install -m 644 "$WORK/e2-build/misc/mke2fs.conf" "$OUT/mke2fs.conf"
install -m 644 "$WORK/e2/NOTICE" "$OUT/e2fsprogs-COPYING"
install -m 644 "$WORK/ntfs/COPYING" "$OUT/ntfs-3g-COPYING"
install -m 644 "$WORK/ntfs/COPYING.LIB" "$OUT/ntfs-3g-COPYING.LIB"

. "$ROOT/components/btrfs-progs/version"
archive=$(fetch "btrfs-progs-v$VERSION.tar.xz" "https://www.kernel.org/pub/linux/kernel/people/kdave/btrfs-progs/btrfs-progs-v$VERSION.tar.xz" "$TARBALL_SHA256")
(
    cd "$ROOT/build/btrfs"
    sh shadow/build.sh "$CL/bin" "$SDK" "$archive" "$WORK"
    "$CC" -O2 -std=gnu11 -Wall -Wextra -Werror -I"$WORK" -Wl,-dead_strip \
        format.c writer.c source.c newfs.c "-Wl,-force_load,$WORK/writer.a" \
        "$WORK/media.o" "$WORK/media-gpt.o" "$WORK/media-darwin.o" \
        -framework IOKit -framework CoreFoundation -lz -lpthread -o "$OUT/mkfs.btrfs"
    tar -xOf "$archive" "btrfs-progs-v$VERSION/COPYING" > "$OUT/btrfs-progs-COPYING"
)

. "$ROOT/components/apfsprogs/version"
archive=$(fetch "apfsprogs-$DIGEST.tar.gz" "https://codeload.github.com/linux-apfs/apfsprogs/tar.gz/$DIGEST" "$TARBALL_SHA256")
(
    cd "$ROOT/build/apfs"
    mkdir "$WORK/apfs"
    sh build.sh "$CL/bin" "$SDK" "$archive" "$WORK/apfs"
    "$CC" -O2 -std=gnu11 -Wall -Wextra -Werror -I"$WORK" -Wl,-dead_strip \
        writer.c newfs.c "-Wl,-force_load,$WORK/apfs/apfs.a" \
        "$WORK/media.o" "$WORK/media-gpt.o" "$WORK/media-darwin.o" \
        -framework IOKit -framework CoreFoundation -o "$OUT/mkapfs"
    tar -xOf "$archive" "apfsprogs-$DIGEST/LICENSE" > "$OUT/apfsprogs-COPYING"
)
