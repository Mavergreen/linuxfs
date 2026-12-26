#!/bin/sh
# platform: host-agnostic -- runs inside the Linux build container
#   usage: build-formatters.sh OUT [--checkers]
#          Builds the Erase formatters and the First Aid checkers (e2fsck, ntfsfix, fsck.f2fs, btrfs, apfsck) for 10.9 into OUT,
#          with their notices and the MIP bundle; --checkers builds only the checkers (tests/fs-test.sh).
set -eu
[ "$#" -eq 1 ] || { [ "$#" -eq 2 ] && [ "$2" = --checkers ]; } || { echo 'usage: build-formatters.sh OUT [--checkers]' >&2; exit 2; }
CHECKERS_ONLY=${2:+yes}
[ "$(uname -s)" = Linux ] || { echo 'build-formatters.sh: Linux host only' >&2; exit 77; }
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/build/msc.sh"
mkdir -p "$1"
OUT=$(cd "$1" && pwd)
CL=$(sh "$SHIPYARD_SCRIPTS/fetch_clang22.sh" "$ROOT/components/clang22")
SDK=$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")
CACHE=${MAVERICKS_SOURCE_CACHE:-$HOME/Library/Caches/mavericks-sources}
mkdir -p "$CACHE"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/linuxfs-format.XXXXXX")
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
for unit in media media-gpt media-darwin wipe; do
    "$CC" -O2 -std=c99 -Wall -Wextra -Werror -Wno-unused-command-line-argument \
        -c "$ROOT/tools/$unit.c" -o "$WORK/$unit.o"
    cp "$ROOT/tools/$unit.h" "$WORK/"
done
FORMATTER_CFLAGS="-O2 -I$WORK -DLINUXFS_FORMATTER_MEDIA_GUARD"
CHECKER_CFLAGS="-O2 -I$WORK -DLINUXFS_CHECKER_MEDIA_GUARD"
export LDFLAGS="$WORK/media.o $WORK/media-gpt.o $WORK/media-darwin.o $WORK/wipe.o -framework IOKit -framework CoreFoundation"
export PKG_CONFIG=/bin/false
(
    cd "$WORK/e2"
    patch -p1 < "$ROOT/patches/formatters/e2fsprogs-media-guard.patch"
)
[ $? -eq 0 ] || exit 1
# spec: patches/formatters/e2fsprogs-media-guard.patch -- one patched source, two builds: the formatters' (its open wipes the
#       disk it admits) and the checkers' (its open never does), each under its own define
mkdir "$WORK/e2-check-build"
(
    cd "$WORK/ntfs"
    patch -p1 < "$ROOT/patches/formatters/ntfs-3g-media-guard.patch"
    autoreconf -fi
)
[ $? -eq 0 ] || exit 1
(
    cd "$WORK/f2fs"
    patch -p1 < "$ROOT/patches/formatters/f2fs-darwin.patch"
    patch -p1 < "$ROOT/patches/formatters/f2fs-media-guard.patch"
    autoreconf -fi
)
[ $? -eq 0 ] || exit 1
cp -R "$WORK/ntfs" "$WORK/ntfs-check"
cp -R "$WORK/f2fs" "$WORK/f2fs-check"
e2_build() {
    cd "$1" &&
    CFLAGS=$2 "$WORK/e2/configure" --build="$BUILD" --host="$TARGET" --disable-nls --disable-fuse2fs --without-libarchive &&
    make -j "$JOBS" libs &&
    make -j "$JOBS" -C "$3" "$4"
}
ntfs_build() {
    cd "$1" &&
    CFLAGS=$2 ./configure --build="$BUILD" --host="$TARGET" --disable-ntfs-3g --disable-shared --enable-static --disable-crypto &&
    make -j "$JOBS" -C libntfs-3g &&
    make -j "$JOBS" -C ntfsprogs "$3"
}
f2fs_build() {
    cd "$1" &&
    CFLAGS=$2 ./configure --build="$BUILD" --host="$TARGET" --disable-shared --enable-static \
        --without-blkid --without-lzo2 --without-lz4 --without-selinux &&
    make -j "$JOBS" -C lib &&
    make -j "$JOBS" -C "$3" "$4"
}
if [ -z "$CHECKERS_ONLY" ]; then
    ( e2_build "$WORK/e2-build" "$FORMATTER_CFLAGS" misc mke2fs ) || exit 1
    ( ntfs_build "$WORK/ntfs" "$FORMATTER_CFLAGS" mkntfs ) || exit 1
    ( f2fs_build "$WORK/f2fs" "$FORMATTER_CFLAGS" mkfs mkfs.f2fs ) || exit 1
    install -m 755 "$WORK/e2-build/misc/mke2fs" "$WORK/ntfs/ntfsprogs/mkntfs" "$WORK/f2fs/mkfs/mkfs.f2fs" "$OUT/"
    install -m 644 "$WORK/e2-build/misc/mke2fs.conf" "$OUT/mke2fs.conf"
fi
( e2_build "$WORK/e2-check-build" "$CHECKER_CFLAGS" e2fsck e2fsck ) || exit 1
( ntfs_build "$WORK/ntfs-check" "$CHECKER_CFLAGS" ntfsfix ) || exit 1
( f2fs_build "$WORK/f2fs-check" "$CHECKER_CFLAGS" fsck fsck.f2fs ) || exit 1
install -m 755 "$WORK/e2-check-build/e2fsck/e2fsck" "$WORK/ntfs-check/ntfsprogs/ntfsfix" "$WORK/f2fs-check/fsck/fsck.f2fs" "$OUT/"
install -m 644 "$WORK/f2fs/COPYING" "$OUT/f2fs-tools-COPYING"
install -m 644 "$WORK/e2/NOTICE" "$OUT/e2fsprogs-COPYING"
install -m 644 "$WORK/ntfs/COPYING" "$OUT/ntfs-3g-COPYING"
install -m 644 "$WORK/ntfs/COPYING.LIB" "$OUT/ntfs-3g-COPYING.LIB"

if [ -z "$CHECKERS_ONLY" ]; then
    . "$ROOT/components/btrfs-progs/version"
    archive=$(fetch "btrfs-progs-v$VERSION.tar.xz" "https://www.kernel.org/pub/linux/kernel/people/kdave/btrfs-progs/btrfs-progs-v$VERSION.tar.xz" "$TARBALL_SHA256")
    (
        cd "$ROOT/build/btrfs"
        sh shadow/build.sh "$CL/bin" "$SDK" "$archive" "$WORK"
        "$CC" -O2 -std=gnu11 -Wall -Wextra -Werror -I"$WORK" -Wl,-dead_strip \
            format.c writer.c newfs.c "-Wl,-force_load,$WORK/writer.a" \
            "$WORK/media.o" "$WORK/media-gpt.o" "$WORK/media-darwin.o" "$WORK/wipe.o" \
            -framework IOKit -framework CoreFoundation -lz -lpthread -o "$OUT/mkfs.btrfs"
        tar -xOf "$archive" "btrfs-progs-v$VERSION/COPYING" > "$OUT/btrfs-progs-COPYING"
    )
    [ $? -eq 0 ] || exit 1
fi
if [ -z "$CHECKERS_ONLY" ]; then
    . "$ROOT/components/xfsprogs/version"
    archive=$(fetch "xfsprogs-$VERSION.tar.xz" "https://www.kernel.org/pub/linux/utils/fs/xfs/xfsprogs/xfsprogs-$VERSION.tar.xz" "$TARBALL_SHA256")
    sh "$ROOT/build/xfs/mkfs.sh" "$CL/bin" "$SDK" "$archive" "$WORK" "$OUT"
    tar -xOf "$archive" "xfsprogs-$VERSION/LICENSES/GPL-2.0" > "$OUT/xfsprogs-COPYING"
    tar -xOf "$archive" "xfsprogs-$VERSION/LICENSES/LGPL-2.1" > "$OUT/xfsprogs-COPYING.LIB"
fi
. "$ROOT/components/btrfs-progs/version"
archive=$(fetch "btrfs-progs-v$VERSION.tar.xz" "https://www.kernel.org/pub/linux/kernel/people/kdave/btrfs-progs/btrfs-progs-v$VERSION.tar.xz" "$TARBALL_SHA256")
sh "$ROOT/build/btrfs/check.sh" "$CL/bin" "$SDK" "$archive" "$WORK" "$OUT"
tar -xOf "$archive" "btrfs-progs-v$VERSION/COPYING" > "$OUT/btrfs-progs-COPYING"

. "$ROOT/components/apfsprogs/version"
archive=$(fetch "apfsprogs-$DIGEST.tar.gz" "https://codeload.github.com/linux-apfs/apfsprogs/tar.gz/$DIGEST" "$TARBALL_SHA256")
sh "$ROOT/build/apfs/apfsck.sh" "$CL/bin" "$SDK" "$archive" "$WORK" "$OUT"
tar -xOf "$archive" "apfsprogs-$DIGEST/LICENSE" > "$OUT/apfsprogs-COPYING"
[ -n "$CHECKERS_ONLY" ] && exit 0
(
    cd "$ROOT/build/apfs"
    mkdir "$WORK/apfs"
    sh build.sh "$CL/bin" "$SDK" "$archive" "$WORK/apfs"
    "$CC" -O2 -std=gnu11 -Wall -Wextra -Werror -I"$WORK" -Wl,-dead_strip \
        writer.c newfs.c "-Wl,-force_load,$WORK/apfs/apfs.a" \
        "$WORK/media.o" "$WORK/media-gpt.o" "$WORK/media-darwin.o" "$WORK/wipe.o" \
        -framework IOKit -framework CoreFoundation -o "$OUT/mkapfs"
    tar -xOf "$archive" "apfsprogs-$DIGEST/LICENSE" > "$OUT/apfsprogs-COPYING"
)
[ $? -eq 0 ] || exit 1

sh "$ROOT/build/build-mip.sh" "$OUT/LinuxFSDiskUtility.bundle"
