#!/bin/sh
# Run on Mavericks with the Linux build container and the pinned archive.
# Only simulated writes and private regular files. Never launch newfs.
set -eu
[ "$#" = 3 ] || { echo 'usage: test.sh CLANG_BIN SDK BTRFS_ARCHIVE (absolute paths under /Users)' >&2; exit 2; }
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
build_archive() {
    docker run --rm --network none -v /Users:/Users:ro -w "$PWD" linuxfs-gate0-host \
        sh -ec 'sh shadow/build.sh "$1" "$2" "$3" /tmp "$4" >&2; cat /tmp/writer.a' sh "$@"
}
build_archive "$@" '' > "$work/writer.a"
build_archive "$@" --test-faults > "$work/fault.a"
link_test() {
    binary=$1 archive=$2
    shift 2
    cc -std=gnu11 -Wall -Wextra -Werror -O2 -Wl,-dead_strip "$@" format.c \
        "-Wl,-force_load,$work/$archive.a" -lz -lpthread -o "$work/$binary"
}
cc -std=gnu11 -Wall -Wextra -Werror -I../../tools test-admission.c -o "$work/test-admission"
"$work/test-admission"
link_test image writer test-image.c
link_test fault fault test-image.c
link_test test-writer writer test-writer.c writer.c
"$work/test-writer"
python3 -B test-faults.py "$work/fault"
python3 -B test-images.py "$work/image"
