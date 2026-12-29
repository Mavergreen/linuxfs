#!/bin/sh
# platform: macOS-only -- a 10.9 guest has clang22, the SDK and the build's liblkl.a, but no Linux
#   usage: lklfuse-mutant-darwin.sh BUILT TOOLS OUT
#          lklfuse and tests/lklfuse-ops, and LKL's host library, compiled again from TOOLS, a changed copy of the patched tools/lkl, against the
#          kernel in BUILT, build/build-lkl-darwin.sh's output. OUT is laid out like BUILT. tests/lib/mutants.py makes a mutant's so
set -eu
[ "$#" -eq 3 ] && [ -f "$1/liblkl.a" ] && [ -f "$2/lklfuse.c" ] || { sed -n 's/^#   usage: /usage: /p' "$0" >&2; exit 2; }
[ "$(uname -s)" = Darwin ] || { echo "lklfuse-mutant-darwin.sh: runs on a Mac" >&2; exit 77; }
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
B=$1 L=$2 OUT=$3 O=$3/obj
CL=$(sh "$SHIPYARD_SCRIPTS/fetch_clang22.sh" "$ROOT/components/clang22")
SDK=$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")
mkdir -p "$O" "$OUT/tests"
F=$(sh "$SHIPYARD_SCRIPTS/fetch_product_pkg.sh" macfuse "$(tr -d '[:space:]' < "$ROOT/components/macfuse/version")" "$OUT/macfuse" | tail -n 1)
cp "$B/liblkl.a" "$OUT/liblkl.a"
# spec: build/build-lkl-darwin.sh -- its flags, its host objects and its links
cc() {
  "$CL/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$SDK" -O2 -g -Wall -Wno-unused-parameter -Wno-pointer-arith -Wno-sign-compare \
    -I"$B/include" -I"$L/include" -I"$L/lib" -D_FILE_OFFSET_BITS=64 "$@"
}
for f in fs iomem net jmp_buf posix-host utils virtio_blk virtio config; do cc -c -o "$O/$f.o" "$L/lib/$f.c"; done
"$CL/bin/llvm-ar" r "$OUT/liblkl.a" "$O"/*.o
cc -c -o "$O/fsrules.o" "$ROOT/tools/fsrules.c"
cc -I"$F/include" -c -o "$O/lklfuse.o" "$L/lklfuse.c"
cc -g0 -fuse-ld=lld -o "$OUT/lklfuse" "$O/lklfuse.o" "$O/fsrules.o" -L"$F/lib" -lfuse3 -framework CoreFoundation "$OUT/liblkl.a" -lpthread
cc -I"$F/include" -I"$L" -c -o "$O/lklfuse-ops.o" "$ROOT/tests/lklfuse-ops-test.c"
cc -g0 -fuse-ld=lld -o "$OUT/tests/lklfuse-ops" "$O/lklfuse-ops.o" "$O/fsrules.o" -Wl,-undefined,dynamic_lookup -framework CoreFoundation "$OUT/liblkl.a" -lpthread
