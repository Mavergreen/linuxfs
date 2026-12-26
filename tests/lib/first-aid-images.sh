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
#          device of two. fa-apfs-mac.img is the clean APFS image with clone-info fields as a newer macOS leaves them, which apfsck does
#          not know: apfsck passes it and apfsck -u does not. fa-ext4-root-inode holds the offset and length of fa-ext4-bad.img's block with the root inode.
#          Volumes with a hiberfil.sys, all but the first marked dirty: a Windows session in it (fa-ntfs-hiber.img, fa-ntfs-hiber-dirty.img, and
#          fa-ntfs-hiber-bad.img, whose $MFTMirr is damaged too); shorter than a page, a session as well (fa-ntfs-short.img); zeroes or nothing in
#          it, no session, with that damage (fa-ntfs-zero-bad.img, fa-ntfs-empty-bad.img); its record destroyed (fa-ntfs-nofile.img), and
#          the root directory's, so that nothing says whether there is one (fa-ntfs-noroot.img); an index block in the root directory that is its own
#          child (fa-ntfs-loop.img). Volumes Windows has not let go of, by $LogFile (restart pages of version 2.0): clean, marked dirty, and with that
#          damage (fa-ntfs-inuse.img, fa-ntfs-inuse-dirty.img, fa-ntfs-inuse-bad.img); one with a torn restart page (fa-ntfs-badlog.img); and one Windows
#          let go of (1.1), with that damage (fa-ntfs-let-go-bad.img).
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
python3 -I "$L/ntfs-edit.py" badmirror fa-ntfs-bad.img
# spec: patches/formatters/ntfs-3g-media-guard.patch linuxfs_hibernated -- an image of each case it tells apart
{ printf hibr; head -c 65532 /dev/zero | tr '\0' s; } > hiber.sys; head -c 65536 /dev/zero > zero.sys; : > empty.sys; head -c 100 /dev/zero > short.sys
for i in hiber zero empty short; do cp fa-ntfs.img fa-ntfs-$i.img; ntfscp -q fa-ntfs-$i.img $i.sys hiberfil.sys; rm $i.sys; done
cp fa-ntfs-hiber.img fa-ntfs-hiber-dirty.img; mv fa-ntfs-zero.img fa-ntfs-zero-bad.img; mv fa-ntfs-empty.img fa-ntfs-empty-bad.img
for i in hiber-dirty zero-bad empty-bad short; do python3 -I "$L/ntfs-edit.py" dirty fa-ntfs-$i.img; done
for i in hiber-bad nofile noroot; do cp fa-ntfs-hiber-dirty.img fa-ntfs-$i.img; done
for i in hiber-bad zero-bad empty-bad; do python3 -I "$L/ntfs-edit.py" badmirror fa-ntfs-$i.img; done
python3 -I "$L/ntfs-edit.py" badfile fa-ntfs-nofile.img; python3 -I "$L/ntfs-edit.py" badroot fa-ntfs-noroot.img
for i in inuse:log2.0 inuse-dirty:log2.0 inuse-bad:log2.0-open badlog:log1.1-torn1 let-go-bad:log1.1; do
  cp fa-ntfs.img fa-ntfs-${i%:*}.img; python3 -I "$L/ntfs-edit.py" ${i#*:} fa-ntfs-${i%:*}.img
done
for i in inuse-bad let-go-bad; do python3 -I "$L/ntfs-edit.py" badmirror fa-ntfs-$i.img; done
python3 -I "$L/ntfs-edit.py" dirty fa-ntfs-inuse-dirty.img
cp fa-ntfs.img fa-ntfs-loop.img; : > none; i=0
while [ $i -lt 60 ]; do ntfscp -q fa-ntfs-loop.img none "z-name-after-hiberfil.sys-to-fill-the-root-directory-$i"; i=$((i + 1)); done; rm none
for i in dirty loop; do python3 -I "$L/ntfs-edit.py" $i fa-ntfs-loop.img; done
for i in hiber-dirty short nofile inuse-dirty; do ntfsinfo -f -m fa-ntfs-$i.img 2> /dev/null | grep -q 'Volume Flags: .* DIRTY' || { echo "first-aid-images.sh: fa-ntfs-$i.img is not dirty" >&2; exit 1; }; done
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
cp fa-apfs.img fa-apfs-mac.img
python3 -I - fa-apfs-mac.img <<'EOP'
import struct, sys
n = 0
with open(sys.argv[1], "r+b") as f:
    data = f.read()
    for off in range(0, len(data), 4096):
        b = bytearray(data[off:off + 4096])
        if b[32:36] != b"APSB": continue
        struct.pack_into("<QQ", b, 0x3d8, 17, struct.unpack_from("<Q", b, 16)[0] + 1)
        s1 = s2 = 0
        for w in struct.unpack_from("<1022I", b, 8):
            s1 = (s1 + w) % 0xffffffff
            s2 = (s2 + s1) % 0xffffffff
        c1 = 0xffffffff - (s1 + s2) % 0xffffffff
        c2 = 0xffffffff - (s1 + c1) % 0xffffffff
        struct.pack_into("<II", b, 0, c1, c2)
        f.seek(off); f.write(b); n += 1
if not n: sys.exit("first-aid-images.sh: no APFS volume superblock")
EOP
apfsck fa-apfs-mac.img || { echo 'first-aid-images.sh: apfsck does not pass fa-apfs-mac.img' >&2; exit 1; }
if apfsck -u fa-apfs-mac.img > fa-apfs-mac.txt 2>&1 || ! grep -q '^Cloneinfo id epoch: not supported' fa-apfs-mac.txt; then echo 'first-aid-images.sh: apfsck -u passes fa-apfs-mac.img' >&2; exit 1; fi
rm fa-apfs-mac.txt
bs=$(dumpe2fs -h fa-ext4-bad.img 2> /dev/null | awk '/^Block size:/ { print $3 }')
debugfs -R 'imap <2>' fa-ext4-bad.img 2> /dev/null | sed -n 's/.*located at block \([0-9]*\),.*/\1/p' | awk -v bs="$bs" '{ print $1 * bs, bs }' > fa-ext4-root-inode
[ -s fa-ext4-root-inode ] || { echo 'first-aid-images.sh: no root inode block' >&2; exit 1; }
