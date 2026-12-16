#!/bin/sh
# Throwaway 10.9 build/launch probe; never opens a disk.
set -eu
[ "$#" -eq 1 ] || exit 2
root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/build/msc.sh"
mkdir -p "$1"
out=$(cd "$1" && pwd)
cl=$(sh "$SHIPYARD_SCRIPTS/fetch_clang22.sh" "$root/components/clang22")
sdk=$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
curl -fsSL --retry 3 https://deb.debian.org/debian/pool/main/f/f2fs-tools/f2fs-tools_1.16.0.orig.tar.xz -o f2fs.tar.xz
printf '%s\n' 'fe25b17422f278e5fc0c6ae9977d814fe3122b5bc82dd92a58296fad57263d9c  f2fs.tar.xz' | sha256sum -c -
mkdir src
tar xf f2fs.tar.xz -C src --strip-components=1
cat > "$work/darwin-cc" <<EOF
#!/bin/sh
exec "$cl/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$sdk" -fuse-ld=lld "\$@"
EOF
chmod +x "$work/darwin-cc"
export CC="$work/darwin-cc" AR="$cl/bin/llvm-ar" RANLIB="$cl/bin/llvm-ranlib"
export NM="$cl/bin/llvm-nm" STRIP="$cl/bin/llvm-strip" PKG_CONFIG=/bin/false CFLAGS=-O2
cd src
autoreconf -fi
./configure --host=x86_64-apple-darwin13 --build="$(cc -dumpmachine)" --disable-shared --enable-static --without-blkid --without-lzo2 --without-lz4 --without-selinux
make -j4 -C lib
make -j4 -C mkfs mkfs.f2fs
install -m 755 mkfs/mkfs.f2fs "$out/"
"$cl/bin/llvm-otool" -L "$out/mkfs.f2fs"
"$cl/bin/llvm-otool" -l "$out/mkfs.f2fs" | grep -A4 LC_VERSION_MIN_MACOSX
