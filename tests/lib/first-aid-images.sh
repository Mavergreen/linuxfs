#!/bin/sh
# platform: host-agnostic -- runs inside the Linux build container (build/linux-host.sh)
#   usage: first-aid-images.sh DIR
#          Makes, in DIR, a clean image of each filesystem First Aid checks (fa-ext4.img, fa-f2fs.img, fa-ntfs.img,
#          fa-btrfs.img, fa-apfs.img) and a damaged copy of each (fa-<fs>-bad.img), and checks with Linux's own checker that
#          each clean one is clean and each damaged one is not, so tests/fs-test.sh knows what the Mac's checkers should say.
#          The damage: ext4, the root directory's link count (debugfs -w); f2fs, the root inode's link count; NTFS, the
#          $MFTMirr copy of record 1; btrfs, both copies of the root tree's first block; APFS, the checkpoint block's checksum.
#          Beside them, volumes that name a second device: fa-f2fs-two.img, whose second member is the file fa-f2fs-2nd.img (named
#          so, relative: its checker runs in DIR), fa-ext4-jdev.img, with its journal on another device, and fa-btrfs-two.img, one
#          device of two. fa-ext4-root-inode holds the offset and length of fa-ext4-bad.img's block with the root inode.
set -eu
[ "$#" -eq 1 ] || { echo 'usage: first-aid-images.sh DIR' >&2; exit 2; }
[ "$(uname -s)" = Linux ] || { echo 'first-aid-images.sh: Linux only' >&2; exit 77; }
L=$(cd "$(dirname "$0")" && pwd)
cd "$1"
truncate -s 16M fa-ext4.img; mkfs.ext4 -q -F -L clean fa-ext4.img
truncate -s 64M fa-f2fs.img; mkfs.f2fs -q -l clean fa-f2fs.img > /dev/null
truncate -s 16M fa-ntfs.img; mkntfs -q -F -Q -L clean fa-ntfs.img > /dev/null 2>&1
truncate -s 128M fa-btrfs.img; mkfs.btrfs -q -f -L clean fa-btrfs.img > /dev/null
truncate -s 32M fa-apfs.img; mkapfs -L clean fa-apfs.img > /dev/null
for fs in ext4 f2fs ntfs btrfs apfs; do cp fa-$fs.img fa-$fs-bad.img; done
debugfs -w -R 'set_inode_field <2> links_count 7' fa-ext4-bad.img > /dev/null 2>&1
blk=$(python3 -I -c '
import struct, sys
with open(sys.argv[1], "rb") as f:
    i = 0
    while True:
        b = f.read(4096)
        if len(b) < 4096: sys.exit("no root inode")
        nid, ino = struct.unpack_from("<II", b, 4096 - 24)
        if nid == 3 and ino == 3 and struct.unpack_from("<H", b, 0)[0] == 0o40755: print(i); break
        i += 1' fa-f2fs-bad.img)
printf '\011' | dd of=fa-f2fs-bad.img bs=1 seek=$((blk * 4096 + 12)) conv=notrunc 2> /dev/null
le() { od -An -t u8 -j "$2" -N 8 "$1" | tr -d ' '; }
cs=$(( $(od -An -t u2 -j 11 -N 2 fa-ntfs-bad.img | tr -d ' ') * $(od -An -t u1 -j 13 -N 1 fa-ntfs-bad.img | tr -d ' ') ))
printf 'linuxfs first aid test damage!!' | dd of=fa-ntfs-bad.img bs=1 seek=$(( $(le fa-ntfs-bad.img 56) * cs + 1024 + 200 )) conv=notrunc 2> /dev/null
rt=$(btrfs inspect-internal dump-super fa-btrfs-bad.img | awk '$1 == "root" { print $2 }')
for ph in $(btrfs-map-logical -l "$rt" fa-btrfs-bad.img 2> /dev/null | awk '/mirror/ { print $6 }'); do
  printf 'linuxfs first aid test damage!!' | dd of=fa-btrfs-bad.img bs=1 seek=$((ph + 200)) conv=notrunc 2> /dev/null
done
printf 'linuxfs first aid test damage!!' | dd of=fa-apfs-bad.img bs=1 seek=$((4096 + 100)) conv=notrunc 2> /dev/null
for fs in ext4 f2fs ntfs btrfs apfs; do
  sh "$L/check-fs.sh" $fs fa-$fs.img > /dev/null 2>&1 || { echo "first-aid-images.sh: fa-$fs.img is not clean" >&2; exit 1; }
  if sh "$L/check-fs.sh" $fs fa-$fs-bad.img > /dev/null 2>&1; then echo "first-aid-images.sh: fa-$fs-bad.img is clean" >&2; exit 1; fi
done
truncate -s 64M fa-f2fs-two.img fa-f2fs-2nd.img; mkfs.f2fs -q -l two -c fa-f2fs-2nd.img fa-f2fs-two.img > /dev/null
truncate -s 16M fa-ext4-jdev.img; mkfs.ext4 -q -F -L jdev -O ^has_journal fa-ext4-jdev.img
debugfs -w -R 'feature has_journal' fa-ext4-jdev.img > /dev/null 2>&1
debugfs -w -R 'set_super_value journal_uuid 11111111-2222-3333-4444-555555555555' fa-ext4-jdev.img > /dev/null 2>&1
dumpe2fs -h fa-ext4-jdev.img 2> /dev/null | grep -qi 'journal uuid: *11111111-2222' || { echo 'first-aid-images.sh: fa-ext4-jdev.img names no journal device' >&2; exit 1; }
truncate -s 128M fa-btrfs-two.img fa-btrfs-2nd.img; mkfs.btrfs -q -f -L two fa-btrfs-two.img fa-btrfs-2nd.img > /dev/null; rm fa-btrfs-2nd.img
bs=$(dumpe2fs -h fa-ext4-bad.img 2> /dev/null | awk '/^Block size:/ { print $3 }')
debugfs -R 'imap <2>' fa-ext4-bad.img 2> /dev/null | sed -n 's/.*located at block \([0-9]*\),.*/\1/p' | awk -v bs="$bs" '{ print $1 * bs, bs }' > fa-ext4-root-inode
[ -s fa-ext4-root-inode ] || { echo 'first-aid-images.sh: no root inode block' >&2; exit 1; }
