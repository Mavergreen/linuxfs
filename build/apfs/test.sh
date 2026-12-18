#!/bin/sh
# Mavericks host, pinned Linux build container and absolute paths under /Users.
# Never opens a device. All output goes to memory, pipes or regular files.
set -eu
[ "$#" = 3 ] || { echo 'usage: test.sh CLANG_BIN SDK APFS_ARCHIVE' >&2; exit 2; }
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
docker run --rm --network none -v /Users:/Users:ro -w "$PWD" linuxfs-gate0-host \
    sh -ec 'sh build.sh "$@" /tmp >&2; cat /tmp/apfs.a' sh "$@" > "$work/apfs.a"
compile() {
    cc -std=gnu11 -Wall -Wextra -Werror -O2 -I../../tools "$@"
}
compile test-admission.c -o "$work/admit"
"$work/admit"
compile test-writer.c writer.c "$work/apfs.a" -o "$work/writer"
"$work/writer"
compile test-generator-faults.c "$work/apfs.a" -o "$work/faults"
"$work/faults"
compile test-generator.c "$work/apfs.a" -o "$work/generator"
python3 -B test-generator.py "$work/generator"
