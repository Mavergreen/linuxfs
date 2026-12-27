#!/bin/sh
# platform: host-agnostic
#   usage: probe-test.sh
#          tools/linuxfs-probe names the filesystem on images Linux made, prints its label, and says "unknown"
#          (exit 1) for anything else, including a file shorter than the superblock it looks for. On Linux it
#          runs the host build; on a Mac it makes the images through build/linux-host.sh and runs the Mac build
#          (clang22, 10.9 SDK), so both builds are tested.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
if [ "$(uname -s)" = Linux ]; then
  D=${PROBE_TEST_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/probe-test.XXXXXX")}
  cc -O2 -Wall -Werror -o "$D/probe" "$ROOT/tools/probe.c" "$ROOT/tools/fsrules.c" || exit 1
  cc -O2 -U_FORTIFY_SOURCE -Wall -Werror -include "$ROOT/tests/lib/probe-guard.h" -o "$D/probe-guard" "$ROOT/tools/probe.c" "$ROOT/tools/fsrules.c" || exit 1
  cc -O2 -Wall -Werror -DLINUXFS_PROBE_NO_MAIN -o "$D/probe-uuid" "$ROOT/tests/probe-uuid.c" "$ROOT/tools/probe.c" || exit 1
  cc -O2 -U_FORTIFY_SOURCE -Wall -Werror -DLINUXFS_PROBE_NO_MAIN -Dpread=probe_test_pread -o "$D/probe-eintr" "$ROOT/tests/lib/probe-eintr.c" "$ROOT/tools/probe.c" || exit 1
else
  . "$ROOT/build/msc.sh"
  D=$HOME/Library/Caches/mm-build/linuxfs-probe-test; rm -rf "$D"; mkdir -p "$D"
  CL=$(sh "$SHIPYARD_SCRIPTS/fetch_clang22.sh" "$ROOT/components/clang22" 2>/dev/null) || exit 1
  SDK=$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh" 2>/dev/null) || exit 1
  "$CL/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$SDK" -O2 -Wall -Werror -fuse-ld=lld \
    -o "$D/probe" "$ROOT/tools/probe.c" "$ROOT/tools/fsrules.c" || exit 1
  "$CL/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$SDK" -O2 -Wall -Werror -fuse-ld=lld \
    -include "$ROOT/tests/lib/probe-guard.h" -o "$D/probe-guard" "$ROOT/tools/probe.c" "$ROOT/tools/fsrules.c" || exit 1
  "$CL/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$SDK" -O2 -Wall -Werror -fuse-ld=lld -DLINUXFS_PROBE_NO_MAIN \
    -o "$D/probe-uuid" "$ROOT/tests/probe-uuid.c" "$ROOT/tools/probe.c" || exit 1
  "$CL/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$SDK" -O2 -Wall -Werror -fuse-ld=lld -DLINUXFS_PROBE_NO_MAIN -Dpread=probe_test_pread \
    -o "$D/probe-eintr" "$ROOT/tests/lib/probe-eintr.c" "$ROOT/tools/probe.c" || exit 1
fi
if [ "$(uname -s)" = Linux ]; then sh "$ROOT/tests/lib/probe-images.sh" "$D" || exit 1
else sh "$ROOT/build/linux-host.sh" sh "$ROOT/tests/lib/probe-images.sh" "$D" || exit 1; fi
n=0 bad=0
want() { # IMAGE OUT RC
  n=$((n + 1)); got=$("$D/probe" "$D/$1" 2>&1); rc=$?
  if [ "$got" = "$2" ] && [ $rc -eq "$3" ]; then echo "ok $n - $1: $2"
  else echo "not ok $n - $1: got '$got' ($rc), want '$2' ($3)"; bad=1; fi
}
T=$(printf '\t')
want ext4.img "ext4${T}my data" 0
want btrfs.img "btrfs${T}backup" 0
want xfs.img "xfs${T}scratch" 0
want ntfs.img "ntfs3${T}Windows" 0
want ntfs-utf.img "ntfs3${T}Données 😀" 0
want ext4-badlabel.img "ext4${T}ok?x" 0
want exfat.img "exfat${T}CARD" 0
want vfat.img "vfat${T}STICK" 0
want fat32.img "vfat${T}BIG32" 0
want f2fs.img "f2fs${T}flash" 0
# spec: tools/probe.c apfs_label -- the fourth field says nocase for an APFS volume case-insensitive as a whole (its superblock's
#       APFS_INCOMPAT_CASE_INSENSITIVE), mkapfs's default; never for a case-sensitive one (mkapfs -s), nor for any other filesystem
want apfs.img "apfs${T}Time Machine${T}${T}nocase" 0
want apfs-cs.img "apfs${T}Sensitive" 0
# spec: tools/probe.c apfs_label -- rdonly: each feature bit for which linux-apfs-rw refuses a read-write mount
for i in dataless sealed volro nxro; do want apfs-$i.img "apfs${T}Time Machine${T}${T}nocase rdonly" 0; done
# spec: tools/probe.c apfs_nx -- the newest checkpoint's container superblock names the volume, not block 0, which linux-apfs-rw
#       leaves stale (its object map's block reused); a newer checkpoint whose checksum is wrong is passed over
want apfs-newer.img "apfs${T}Renamed${T}${T}nocase" 0
want apfs-torn.img "apfs${T}Renamed${T}${T}nocase" 0
# spec: .superpowers/sdd/2026-12-24-rename-format-ux/task-2c-review.md Important 1, Minor 1 -- crafted containers, read by a probe whose
#       buffers follow an unreadable page: no read before a buffer, and at most 8 MiB of checkpoints
guarded() { # IMAGE OUT: probe-guard says OUT, and reads no more than 9 MiB in all
  n=$((n + 1)); got=$(PROBE_READS=$D/reads "$D/probe-guard" "$D/$1" 2>&1); rc=$?; reads=$(cat "$D/reads" 2>/dev/null); rm -f "$D/reads"
  if [ "$got" = "$2" ] && [ $rc -eq 0 ] && [ "${reads:-99999999}" -le 9437184 ]; then echo "ok $n - $1, guarded: $2 ($reads bytes read)"
  else echo "not ok $n - $1, guarded: got '$got' (rc $rc, ${reads:-?} bytes read), want '$2' (0, at most 9437184)"; bad=1; fi
}
guarded apfs.img "apfs${T}Time Machine${T}${T}nocase"
guarded ntfs-dirty.img "ntfs3${T}Windows${T}${T}dirty"
guarded ntfs-log2.0-dirty.img "ntfs3${T}Windows${T}${T}dirty inuse"
guarded ntfs-log2.0-none1-none2.img "ntfs3${T}Windows${T}${T}badlog"
guarded apfs-pastend.img "apfs${T}"
guarded apfs-many.img "apfs${T}Time Machine${T}${T}nocase"
n=$((n + 1)); m=$("$D/probe" "$D/fusion-ssd.img"); t=$("$D/probe" "$D/fusion-hdd.img")
u=$(printf '%s\n' "$m" | sed -n "s/^apfs${T}Fused${T}fusion-main \([0-9a-f]\{32\}\)${T}nocase\$/\1/p")
if [ -n "$u" ] && [ "$t" = "apfs${T}${T}fusion-tier2 $u" ]; then echo "ok $n - a Fusion container's two devices name their roles and the same container"
else echo "not ok $n - Fusion: main '$m', second '$t'"; bad=1; fi
# spec: tools/probe.c -- the fourth field: a dirty NTFS volume, an encrypted APFS volume (macOS made it: volume 0 encrypted)
want ntfs-dirty.img "ntfs3${T}Windows${T}${T}dirty" 0
# spec: tools/probe.c ntfs_log -- whether Windows let go of an NTFS volume, by $LogFile (tests/lib/probe-images.sh, which has ntfs-3g judge each): the
#       newer restart page counts; an empty journal (ntfs.img, as mkntfs leaves it, and ntfs-hiberzero.img, which ntfscp wrote) is one let go of
want ntfs-hiberzero.img "ntfs3${T}Windows" 0
for i in log1.1 log2.0-new1.1; do want ntfs-$i.img "ntfs3${T}Windows" 0; done
for i in log2.0 log2.0-open log2.0-old1.1 log2.0-torn1 log2.0-torn2 log2.0-none1; do want ntfs-$i.img "ntfs3${T}Windows${T}${T}inuse" 0; done
for i in log3.0 log1.1-torn1 log1.1-torn2 log1.1-none1 log2.0-none1-none2 nolog; do want ntfs-$i.img "ntfs3${T}Windows${T}${T}badlog" 0; done
want ntfs-log2.0-dirty.img "ntfs3${T}Windows${T}${T}dirty inuse" 0
want ntfs-4k.img "ntfs3${T}four thousand${T}${T}dirty inuse" 0
# spec: tools/probe.c ntfs_log -- volumes Windows itself made (tests/fixtures/ntfs/made-by-windows.txt): in use though not dirty, and ejected
for i in inuse-idle released-shell; do gunzip -c "$ROOT/tests/fixtures/ntfs/$i.img.gz" > "$D/$i.img"; done
want inuse-idle.img "ntfs3${T}Windismount${T}${T}inuse" 0
want released-shell.img "ntfs3${T}Winshell" 0
rm -f "$D/inuse-idle.img" "$D/released-shell.img"
gunzip -c "$ROOT/tests/fixtures/apfs/enc.img.gz" > "$D/enc.img"
n=$((n + 1)); got=$("$D/probe" "$D/enc.img"); rc=$?
case $got in "apfs${T}"*"${T}${T}encrypted nocase") test $rc -eq 0 ;; *) false ;; esac
if test $? -eq 0; then echo "ok $n - enc.img: an encrypted APFS volume says so, and that macOS made it case-insensitive ($got)"; else echo "not ok $n - enc.img: got '$got' ($rc)"; bad=1; fi
# spec: tools/probe.c apfs_label -- no other filesystem's probe says nocase (their case-folding, where there is any, is per directory)
n=$((n + 1)); cs=
for i in ext4 btrfs xfs ntfs ntfs-dirty f2fs exfat vfat fat32 apfs-cs fusion-hdd apfs-magic; do
  case $("$D/probe" "$D/$i.img") in *nocase*) cs="$cs $i" ;; esac
done
if test -z "$cs"; then echo "ok $n - nocase_only_apfs: no case-sensitive or non-APFS volume says nocase"; else echo "not ok $n - nocase_only_apfs: said by$cs"; bad=1; fi
want short.img unknown 1
want ext4-cut.img unknown 1
want zero.img unknown 1
want hfs-magic.img unknown 1
want apfs-magic.img "apfs${T}" 0
want ext-bogus.img unknown 1
n=$((n + 1)); "$D/probe" "$D/missing" > /dev/null 2>&1; rc=$?
if [ $rc -eq 2 ]; then echo "ok $n - an unreadable path exits 2"; else echo "not ok $n - missing file exit $rc, want 2"; bad=1; fi
# spec: tools/probe.c linuxfs_probe_uuid -- filesystem UUIDs (-k): equal to blkid's, case-insensitively; none for ntfs, vfat, exfat
#       (f2fs reports its own, as every other filesystem a bundle claims does, so DiskArbitration knows it by one)
uuid() { # IMAGE: the expected UUID, from blkid on Linux
  if [ "$(uname -s)" = Linux ]; then blkid -s UUID -o value "$D/$1"; else sh "$ROOT/build/linux-host.sh" blkid -s UUID -o value "$D/$1"; fi
}
for i in ext4 btrfs xfs apfs f2fs; do
  n=$((n + 1)); want_u=$(uuid $i.img | tr a-f A-F); got=$("$D/probe-uuid" "$D/$i.img"); rc=$?
  if [ -n "$want_u" ] && [ "$got" = "$want_u" ] && [ $rc -eq 0 ]; then echo "ok $n - $i.img: UUID $got"
  else echo "not ok $n - $i.img: UUID got '$got' ($rc), want '$want_u'"; bad=1; fi
  # spec: tools/probe.c main -- linuxfs-probe --uuid PATH prints the same (the CLI's linuxfs ignore writes it as UUID=)
  n=$((n + 1)); got=$("$D/probe" --uuid "$D/$i.img"); rc=$?
  if [ "$got" = "$want_u" ] && [ $rc -eq 0 ]; then echo "ok $n - linuxfs-probe --uuid $i.img: $got"
  else echo "not ok $n - linuxfs-probe --uuid $i.img: got '$got' ($rc), want '$want_u'"; bad=1; fi
done
for i in ntfs zero; do
  n=$((n + 1)); got=$("$D/probe" --uuid "$D/$i.img" 2>/dev/null); rc=$?
  if [ -z "$got" ] && [ $rc -eq 1 ]; then echo "ok $n - linuxfs-probe --uuid $i.img: none, exit 1"
  else echo "not ok $n - linuxfs-probe --uuid $i.img: got '$got' ($rc), want none (1)"; bad=1; fi
done
n=$((n + 1)); "$D/probe" --uuid "$D/missing" > /dev/null 2>&1; rc=$?
if [ $rc -eq 2 ]; then echo "ok $n - linuxfs-probe --uuid of an unreadable path exits 2"; else echo "not ok $n - --uuid missing exit $rc, want 2"; bad=1; fi
for i in ntfs vfat exfat fat32; do
  n=$((n + 1)); got=$("$D/probe-uuid" "$D/$i.img"); rc=$?
  if [ -z "$got" ] && [ $rc -eq 1 ]; then echo "ok $n - $i.img: no UUID"
  else echo "not ok $n - $i.img: UUID got '$got' ($rc), want none (1)"; bad=1; fi
done
# spec: tools/probe.c linuxfs_probe_uuid -- a zeroed UUID is none (as blkid); the Fusion main device has the container's, its tier2 none; edge cases in one process
cp "$D/ext4.img" "$D/ext4-nouuid.img"; dd if=/dev/zero of="$D/ext4-nouuid.img" bs=1 seek=$((1024 + 0x68)) count=16 conv=notrunc 2>/dev/null
head -c 2048 "$D/btrfs.img" > "$D/btrfs-cut.img"
none() { # NAME WHY ARGS...: the driver prints nothing and exits 1
  n=$((n + 1)); w=$1; shift; got=$("$D/probe-uuid" "$@"); rc=$?
  if [ -z "$got" ] && [ $rc -eq 1 ]; then echo "ok $n - $w"; else echo "not ok $n - $w: got '$got' ($rc), want none (1)"; bad=1; fi
}
none "ext4-nouuid.img: an all-zero UUID is none" "$D/ext4-nouuid.img"
none "btrfs-cut.img: a truncated btrfs image is not recognised, so no UUID" "$D/btrfs-cut.img"
none "a 36-byte buffer is too small" --small "$D/ext4.img"
none "no stale UUID after a failed probe (unknown)" --stale "$D/ext4.img" "$D/zero.img"
none "no stale UUID after a failed probe (short)" --stale "$D/ext4.img" "$D/short.img"
none "Fusion tier2 device: no UUID" "$D/fusion-hdd.img"
n=$((n + 1)); want_u=$(uuid fusion-ssd.img | tr a-f A-F); got=$("$D/probe-uuid" "$D/fusion-ssd.img"); rc=$?
if [ -n "$want_u" ] && [ "$got" = "$want_u" ] && [ $rc -eq 0 ]; then echo "ok $n - Fusion main device: the container's UUID $got"
else echo "not ok $n - Fusion main: got '$got' ($rc), want '$want_u'"; bad=1; fi
# spec: tools/fsrules.h fsrules_access -- linuxfs-probe --access TYPE FUSION FLAGS [WORD...]: the CLI's way to the same rule
acc() { # WANT ARGS...
  n=$((n + 1)); w=$1; shift; got=$("$D/probe" --access "$@" 2>/dev/null); rc=$?
  if [ "$got" = "$w" ] && [ $rc -eq 0 ]; then echo "ok $n - --access $*: $w"
  else echo "not ok $n - --access $*: got '$got' ($rc), want '$w'"; bad=1; fi
}
acc rw ext4 "" ""
acc "ro asked" ext4 "" "" ro
acc "ro ReadOnly" ext4 "" "" readonly
acc "ro apfs" apfs "" ""
acc rw apfs "" "" apfs-write
acc "ro fusion" apfs "fusion-main 0011" "" apfs-write
acc "ro encrypted" apfs "" "encrypted" apfs-write
acc "refuse encrypted" apfs "" "encrypted" before-login
acc "ro dirty" ntfs3 "" "dirty"
acc "ro inuse" ntfs3 "" "dirty inuse"
acc "ro badlog" ntfs3 "" "badlog"
acc "ro rdonly" apfs "" "nocase rdonly" apfs-write
n=$((n + 1)); "$D/probe" --access ext4 "" "" bogus > /dev/null 2>&1; rc=$?
if [ $rc -eq 2 ]; then echo "ok $n - --access with an unknown word is misuse (2)"; else echo "not ok $n - --access bogus: exit $rc, want 2"; bad=1; fi
n=$((n + 1)); "$D/probe" --access ext4 "" > /dev/null 2>&1; rc=$?
if [ $rc -eq 2 ]; then echo "ok $n - --access without FLAGS is misuse (2)"; else echo "not ok $n - --access short: exit $rc, want 2"; bad=1; fi
# spec: tools/probe.c main -- linuxfs-probe --groups: the process's own groups (the kernel's getgroups), decimal, on one line; the CLI's
#       share_opt reads them, never id -G, which asks the directory
n=$((n + 1)); got=$("$D/probe" --groups 2>&1); rc=$?
if [ $rc -eq 0 ] && [ "$(printf '%s\n' "$got" | wc -l | tr -d ' ')" = 1 ] && printf '%s\n' "$got" | grep -qE '^[0-9]+( [0-9]+)*$' &&
   case " $got " in *" $(id -g) "*) true ;; *) false ;; esac; then echo "ok $n - groups_format: --groups prints one line of decimal ids, with $(id -g) ($got)"
else echo "not ok $n - groups_format: --groups got '$got' ($rc), want one line of decimal ids holding $(id -g)"; bad=1; fi
if [ "$(uname -s)" = Darwin ]; then
  # spec: tools/probe.c -- the kernel's getgroups (_getgroups), never getgroups$DARWIN_EXTSN, which asks the directory as id -G does
  n=$((n + 1)); u=$("$CL/bin/llvm-nm" -u "$D/probe" 2>&1)
  if printf '%s\n' "$u" | grep -qx '_getgroups' && ! printf '%s\n' "$u" | grep -qF 'getgroups$DARWIN_EXTSN'; then echo "ok $n - groups_kernel: linuxfs-probe imports _getgroups, not _getgroups\$DARWIN_EXTSN"
  else echo "not ok $n - groups_kernel: nm -u: $(printf '%s\n' "$u" | grep getgroups | tr '\n' ' ')"; bad=1; fi
fi
if [ "$(uname -s)" = Darwin ]; then
  # spec: tools/probe.c mount_at -- which mount a path is the root of, told by the filesystem's ID and never by a name: HFS+ keeps a name
  #       decomposed by its own rules, so `Café` is not the string the mount table has
  t() { n=$((n + 1)); if [ "$1" = 0 ]; then echo "ok $n - mount_at: $2"; else echo "not ok $n - mount_at: $2"; bad=1; fi; }
  tb=$(printf '\t'); V=${D:?}/vols; mkdir -p "$V"
  got=$("$D/probe" --mounts 2>&1); rc=$?
  [ $rc -eq 0 ] && printf '%s\n' "$got" | grep -qE "^[0-9a-f]+:[0-9a-f]+$tb/dev/[^$tb]*$tb/${tb}hfs${tb}rw${tb}0\$"; t $? "--mounts lists / with an ID, its source, type, mode and owner ($(printf '%s\n' "$got" | head -n 1))"
  one=$("$D/probe" --mount-at / 2>&1); [ $? -eq 0 ] && printf '%s\n' "$got" | grep -qxF "$one"; t $? "--mount-at / is that line"
  for p in /usr /private/tmp "$D/none" "$D/ext4.img"; do out=$("$D/probe" --mount-at "$p" 2>&1); rc=$?; [ $rc -eq 1 ] && [ -z "$out" ]; t $? "$p is no mount's root (rc $rc: $out)"; done
  "$D/probe" --mount-at > /dev/null 2>&1; [ $? -eq 2 ]; t $? "--mount-at without a path is misuse (2)"
  mnt_hfs() { # NAME: an HFS+ image mounted at V/NAME; its disk goes to dk
    # platform: guarded macOS-only call -- only where uname says Darwin, above
    mkdir -p "$V/$1"; rm -f "$D/h.dmg"; hdiutil create -quiet -size 4m -fs HFS+ -volname x "$D/h.dmg" || return 1
    # platform: guarded macOS-only call -- only where uname says Darwin, above
    dk=$(hdiutil attach -nobrowse -mountpoint "$V/$1" "$D/h.dmg" | awk 'NR == 1 { print $1 }'); }
  nfd=$(printf 'Cafe\314\201')
  # platform: 10.9 -- HFS+'s decomposition is not NFD everywhere: U+2126 (ohm) and U+F900 are ranges it treats its own way
  for nm in Café "$nfd" 한글 ガぎ 'Ω豈'; do
    mnt_hfs "$nm"; out=$("$D/probe" --mount-at "$V/$nm" 2>&1); rc=$?
    [ $rc -eq 0 ] && case $out in *"$tb$dk"*"$tb$V/"*"${tb}hfs$tb"*) true ;; *) false ;; esac; t $? "$nm: found by the name as typed (rc $rc: $out)"
    [ "$nm" != Café ] || { out2=$("$D/probe" --mount-at "$V/$nfd" 2>&1); [ -n "$out" ] && [ "$out2" = "$out" ]; t $? "and by the decomposed name, the same mount"; }
    ln -s "$V/$nm" "$D/ln"; out2=$("$D/probe" --mount-at "$D/ln" 2>&1); rm -f "$D/ln"; [ -n "$out" ] && [ "$out2" = "$out" ]; t $? "$nm: and through a symlink"
    mkdir -p "$V/$nm/sub"; out2=$("$D/probe" --mount-at "$V/$nm/sub" 2>&1); rc=$?; [ $rc -eq 1 ] && [ -z "$out2" ]; t $? "$nm: a folder inside is no mount's root (rc $rc)"
    [ "$nm" != Café ] || {   # spec: tools/probe.c mount_of -- the table keeps the name it was mounted by, when a folder above it is moved
      mv "$V" "$V.moved"; out2=$("$D/probe" --mount-at "$V.moved/$nm" 2>&1); [ -n "$out" ] && [ "$out2" = "$out" ]; t $? "a folder above it moved: found where it is now ($out2)"
      out2=$("$D/probe" --mount-at "$V/$nm" 2>&1); rc=$?; [ $rc -eq 1 ] && [ -z "$out2" ]; t $? "and not where it was (rc $rc: $out2)"
      mv "$V.moved" "$V"; id=${out%%"$tb"*}
      out2=$("$D/probe" --unmount "$id" / 2>&1); rc=$?; [ $rc -eq 1 ] && "$D/probe" --mounts | grep -q "^$id$tb"; t $? "--unmount ID at a path that leads to another mount refuses (rc $rc: $out2)"
      out2=$("$D/probe" --unmount "$id" "$V/$nm/sub" 2>&1); rc=$?; [ $rc -eq 1 ] && "$D/probe" --mounts | grep -q "^$id$tb"; t $? "and at a folder inside it (rc $rc: $out2)"
      out2=$("$D/probe" --unmount "$id" "$V/$nm" 2>&1); rc=$?; [ $rc -eq 0 ] && ! "$D/probe" --mounts | grep -q "^$id$tb"; t $? "and at its own mount point unmounts it (rc $rc: $out2)"
    }
    # platform: guarded macOS-only call -- only where uname says Darwin, above
    hdiutil detach -quiet "$dk"; out2=$("$D/probe" --mount-at "$V/$nm" 2>&1); rc=$?; [ $rc -eq 1 ] && [ -z "$out2" ]; t $? "$nm: and unmounted, nothing (rc $rc: $out2)"
    rmdir "${V:?}/${nm:?}" 2>/dev/null
  done
  rm -f "$D/h.dmg"
  # spec: tools/probe.c mount_at -- where stat says nothing (the filesystem denies this user, or does not answer within 2 s), the table's own exact name does
  "$CL/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$SDK" -O2 -Wall -Werror -fuse-ld=lld -DLINUXFS_PROBE_TEST_STAT -o "$D/probe-stat" "$ROOT/tools/probe.c" "$ROOT/tools/fsrules.c" || exit 1
  for how in deny hang; do
    case $how in deny) want=0 none=1 ;; hang) want=3 none=3 ;; esac   # 3: it did not answer
    s0=$(date +%s); out=$(PROBE_TEST_STAT=$how "$D/probe-stat" --mount-at / 2>&1); rc=$?; s1=$(date +%s)
    [ $rc -eq $want ] && [ "$out" = "$one" ] && [ $((s1 - s0)) -le 4 ]; t $? "stat that would $how: the table's exact name (rc $rc, $((s1 - s0)) s)"
    out=$(PROBE_TEST_STAT=$how "$D/probe-stat" --mount-at /usr 2>&1); rc=$?; [ $rc -eq $none ] && [ -z "$out" ]; t $? "stat that would $how: and no other name (rc $rc)"
  done
fi
# spec: tools/probe.h linuxfs_probe_stop -- a read the probe's caller's SIGTERM interrupts (EINTR) gives up only
#       once the flag it points at is set; unset, or a flag of 0, and the probe reads on (tests/lib/probe-eintr.c injects one EINTR)
eintr() { # MODE WANT WHAT
  n=$((n + 1)); got=$("$D/probe-eintr" "$D/ext4.img" "$1" 2>&1 | tr '\n' ' ')
  if test "$got" = "$2"; then echo "ok $n - probe_stop: $3"; else echo "not ok $n - probe_stop: $3: got '$got', want '$2'"; bad=1; fi; }
eintr null "ext4 - injected 1 " "with no flag, an EINTR is read past: ext4"
eintr zero "ext4 - injected 1 " "with a flag of 0, an EINTR is read past: ext4"
eintr one "NULL EINTR injected 1 " "with the flag set, an EINTR gives up: NULL, EINTR"
[ $bad != 0 ] || [ "$(uname -s)" = Linux ] || rm -f "$D"/*.img
echo "1..$n"; exit $bad
