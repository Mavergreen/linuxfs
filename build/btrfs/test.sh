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
link_test test-writer writer test-writer.c writer.c source.c
"$work/test-writer"
cc -std=gnu11 -Wall -Wextra -Werror -dynamiclib source.c -o "$work/source.dylib"
python3 -B test-source.py "$work/source.dylib" "$work/image"
python3 -B test-faults.py "$work/fault"
python3 -B test-images.py "$work/image"
link_test existing writer test-existing.c writer.c source.c
docker run --rm --network none linuxfs-gate0-host sh -ec '
    cd /tmp
    mkdir payload
    echo PREVIOUS-BTRFS-VOLUME >payload/previous.txt
    truncate -s 268394496 prior.img
    mkfs.btrfs -q -L PREVIOUS -m dup -d single --rootdir payload prior.img >&2
    btrfs check --readonly prior.img >&2
    gzip -c prior.img' > "$work/old.gz"
python3 -B - "$work/old.gz" "$work/existing" <<'PY'
import gzip
import subprocess
import sys
with gzip.open(sys.argv[1]) as f:
    data=f.read()
result=subprocess.run([sys.argv[2]],input=data,stdout=subprocess.PIPE,check=True)
if len(result.stdout)!=268394496 or data[65568:65584]==result.stdout[65568:65584]:
    raise ValueError('short output or unchanged UUID')
subprocess.run(['docker','run','--network','none','--rm','-i','linuxfs-gate0-host',
                'sh','-ec','''cat >/tmp/fresh
                test "$(blkid -p -s LABEL -o value /tmp/fresh)" = Fresh
                btrfs check --readonly /tmp/fresh
                btrfs check --readonly --super 1 /tmp/fresh
                mkdir /tmp/data
                btrfs restore /tmp/fresh /tmp/data
                test -z "$(ls -A /tmp/data)"'''],input=result.stdout,check=True)
PY
