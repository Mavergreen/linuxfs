#!/bin/sh
# File-image-only 10.9 build/launch probe. Not a product formatter.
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
pin=3721463ba7f539e532907bc1d10ed5b9a97d0449
curl -fsSL --retry 3 "https://codeload.github.com/linux-apfs/apfsprogs/tar.gz/$pin" -o apfs.tar.gz
printf '%s\n' '5cda1bf9678dc2ad9c99c77e243cc31d4941f1b873fc6b596b787fe176bfd08e  apfs.tar.gz' | sha256sum -c -
tar xf apfs.tar.gz --strip-components=1
patch -p1 < "$root/erase-spike/apfs-darwin-file-only.patch"
cat > "$work/darwin-cc" <<EOF
#!/bin/sh
exec "$cl/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$sdk" -fuse-ld=lld "\$@"
EOF
chmod +x "$work/darwin-cc"
short_pin=$(printf '%s' "$pin" | cut -c 1-8)
make -j4 -C mkapfs CC="$work/darwin-cc" AR="$cl/bin/llvm-ar" GIT_COMMIT="$short_pin"
install -m 755 mkapfs/mkapfs "$out/"
"$cl/bin/llvm-otool" -L "$out/mkapfs"
"$cl/bin/llvm-otool" -l "$out/mkapfs" | grep -A4 LC_VERSION_MIN_MACOSX
