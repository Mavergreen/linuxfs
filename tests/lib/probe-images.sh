#!/bin/sh
# platform: host-agnostic
#   usage: probe-images.sh DIR
#          Makes the small images tests/probe-test.sh probes, with Linux's mkfs tools: one per filesystem, labelled
#          where the filesystem has a label linuxfs-probe reads, plus a short, a cut and an all-zero file. Linux only.
set -eu
[ "$(uname -s)" = Linux ] || { echo "probe-images.sh: needs Linux's mkfs tools" >&2; exit 77; }
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$1"
truncate -s 128M ext4.img; mkfs.ext4 -q -F -L "my data" ext4.img
truncate -s 128M btrfs.img; mkfs.btrfs -q -f -L backup btrfs.img >/dev/null
truncate -s 320M xfs.img; mkfs.xfs -q -f -L scratch xfs.img
truncate -s 64M ntfs.img; mkntfs -q -F -Q -L Windows ntfs.img >/dev/null
truncate -s 64M exfat.img; mkfs.exfat -L CARD exfat.img >/dev/null
truncate -s 64M vfat.img; mkfs.vfat -n STICK vfat.img >/dev/null
truncate -s 64M fat32.img; mkfs.vfat -F 32 -n BIG32 fat32.img >/dev/null
truncate -s 128M f2fs.img; mkfs.f2fs -q -l flash f2fs.img >/dev/null
truncate -s 64M apfs.img; mkapfs -L "Time Machine" apfs.img >/dev/null
# spec: tools/probe.c apfs_label -- mkapfs makes a case-insensitive volume unless -s asks for a case-sensitive one
truncate -s 64M apfs-cs.img; mkapfs -s -L Sensitive apfs-cs.img >/dev/null
# spec: tools/probe.c apfs_nx -- containers as linux-apfs-rw leaves them: block 0 stale, a newer checkpoint (apfs-newer.img),
#       and beyond it a torn one (apfs-torn.img); and two crafted ones: an object map value offset past the end of its block
#       (apfs-pastend.img), and a 16 MiB checkpoint area (apfs-many.img)
python3 -I "$HERE/apfs-checkpoint.py" apfs.img apfs-newer.img apfs-torn.img apfs-pastend.img apfs-many.img
# spec: tools/probe.c apfs_label -- volumes linux-apfs-rw will only mount read-only, by each of the feature bits it refuses to write
python3 -I "$HERE/apfs-checkpoint.py" --rdonly apfs.img apfs-dataless.img apfs-sealed.img apfs-volro.img apfs-nxro.img
# spec: tools/probe.c --
#       a label that is not UTF-8, and a non-ASCII NTFS label (UTF-16 on disk)
truncate -s 128M ext4-badlabel.img; mkfs.ext4 -q -F -L "$(printf 'ok\377x')" ext4-badlabel.img
truncate -s 64M ntfs-utf.img; mkntfs -q -F -Q -L "Données 😀" ntfs-utf.img >/dev/null
# spec: tools/probe.c --
#       an APFS Fusion container: main device (an SSD) and second device (an HDD); each says which it is, and of which
truncate -s 64M fusion-ssd.img; truncate -s 256M fusion-hdd.img; mkapfs -L Fused -F fusion-hdd.img fusion-ssd.img >/dev/null
# spec: tools/probe.c --
#       a dirty NTFS volume (ntfs3 will not write it): VOLUME_IS_DIRTY (1) set in $Volume's $VOLUME_INFORMATION flags, as
#       Windows leaves it, in the MFT and its mirror ($MFTMirr, which ntfs-3g compares); the record's update sequence
#       fixups are left alone (the flags never sit at a sector's end)
cp ntfs.img ntfs-dirty.img
python3 - ntfs-dirty.img <<'EOP'
import struct, sys
f = open(sys.argv[1], 'r+b'); b = f.read(512)
bps, spc = struct.unpack_from('<HB', b, 0x0b); cpr = struct.unpack_from('<b', b, 0x40)[0]
rs = 1 << -cpr if cpr < 0 else cpr * spc * bps
for lcn in struct.unpack_from('<QQ', b, 0x30):
    off = lcn * spc * bps + 3 * rs; f.seek(off); r = bytearray(f.read(rs))
    a = struct.unpack_from('<H', r, 0x14)[0]
    while struct.unpack_from('<I', r, a)[0] != 0x70: a += struct.unpack_from('<I', r, a + 4)[0]
    v = a + struct.unpack_from('<H', r, a + 0x14)[0] + 10
    assert v % bps < bps - 2
    f.seek(off + v); f.write(struct.pack('<H', struct.unpack_from('<H', r, v)[0] | 1))
EOP
ntfsinfo -f -m ntfs-dirty.img 2>/dev/null | grep -q 'Volume Flags: .* DIRTY' || { echo "probe-images.sh: ntfs-dirty.img is not dirty" >&2; exit 1; }
# spec: patches/lkl/0025-lklfuse-ntfs-hibercheck.patch -- NTFS volumes with a hiberfil.sys in the root and no dirty flag, as a Windows disk
#       pulled after hibernation or Fast Startup has: its first bytes the hibernation signature (hiber); all zeroes (hiberzero),
#       which ntfs-3g's ntfs_volume_check_hiberfile takes as no session; empty (hiberempty)
{ printf hibr; head -c 65532 /dev/zero | tr '\0' s; } > hiber.sys; head -c 65536 /dev/zero > hiberzero.sys; : > hiberempty.sys
for i in hiber hiberzero hiberempty; do
  cp ntfs.img ntfs-$i.img; ntfscp -q ntfs-$i.img $i.sys hiberfil.sys; rm $i.sys
  ! ntfsinfo -m ntfs-$i.img 2>/dev/null | grep 'Volume Flags' | grep -q DIRTY || { echo "probe-images.sh: ntfs-$i.img is dirty" >&2; exit 1; }
done
head -c 600 /dev/zero > short.img
head -c 1100 ext4.img > ext4-cut.img
head -c 1048576 /dev/zero > zero.img
# spec: tools/probe.c --
#       Not ext4, though the ext magic 0xEF53 sits at 1080 with a plausible superblock around it:
#       an HFS+ header ("H+" at 1024), an APFS container ("NXSB" at 32), and ext fields no filesystem has.
put() { printf "$2" | dd of="$1" bs=1 seek="$3" conv=notrunc 2>/dev/null; }
fake_ext() { head -c 1048576 /dev/zero > "$1"; put "$1" '\123\357' 1080; put "$1" '\001' 1064; put "$1" '\002' 1048; }
fake_ext hfs-magic.img; put hfs-magic.img 'H+' 1024
fake_ext apfs-magic.img; put apfs-magic.img 'NXSB' 32
fake_ext ext-bogus.img; put ext-bogus.img '\040' 1048
