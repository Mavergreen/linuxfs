#!/bin/sh
# platform: macOS-only -- mounts Linux filesystems through macFUSE; as a user, with no sudo
#   usage: mount-names.sh cli|da
#          A volume whose name the Mac spells its own way (`Café` decomposed, Hangul, kana with a dakuten) mounts, is in `linuxfs status`,
#          and unmounts by its mount point as anyone may type it, by its image or by its disk; of two mounts, only the one asked for.
#            cli  `linuxfs mount IMAGE`, and the bundles' own call of the CLI (da-mount), made here by this user, on an attached image
#            da   the installed product: `diskutil mount`, then status, a rename to an accented name, and unmount
#          LINUXFS_CLI, LINUXFS_LKLFUSE and LINUXFS_PROBE test another build than the installed one (cli). MKE2FS makes the volumes (default: the
#          installed ext4 bundle's). Exit 0 all right, 1 not, 77 with no arguments or where it cannot run.
set -u
case ${1:-} in cli|da) path=$1 ;; *) echo "usage: mount-names.sh cli|da -- skipping"; exit 77 ;; esac
[ "$(uname -s)" = Darwin ] || { echo "not a Mac -- skipping"; exit 77; }
[ "$(id -u)" != 0 ] || { echo "mount-names.sh: run it as a user: volumes are mounted by users" >&2; exit 1; }
HERE=$(cd "$(dirname "$0")" && pwd)
L=${LINUXFS_CLI:-/usr/local/mavergreen/linuxfs/bin/linuxfs}
MKE2FS=${MKE2FS:-/System/Library/Filesystems/macfuse_ext4.fs/Contents/Resources/mke2fs}
if ! [ -f "$L" ] || ! [ -x "$MKE2FS" ]; then echo "no $L or no $MKE2FS -- skipping"; exit 77; fi
W=$(mktemp -d /private/tmp/linuxfs-names.XXXXXX) || exit 1
if [ "$path" = cli ]; then   # nothing of this user's linuxfs is read or written
  LINUXFS_DOMAIN=dev.mavergreen.linuxfs.names-test LINUXFS_MACHINE_DOMAIN=$W/no-machine-domain LINUXFS_OPEN=$W/no-opener LINUXFS_VOLUMES=$W/Volumes
  LINUXFS_STATE=$W/state LINUXFS_LOGS=$W/logs LINUXFS_LOCKS=$W/locks
  export LINUXFS_DOMAIN LINUXFS_MACHINE_DOMAIN LINUXFS_OPEN LINUXFS_VOLUMES LINUXFS_STATE LINUXFS_LOGS LINUXFS_LOCKS
fi
V=$W/Volumes; mkdir -p "$V"
n=0 bad=0 dk=
ok() { n=$((n + 1)); if [ "$1" = 0 ]; then echo "ok $n - $2"; else echo "not ok $n - $2"; bad=1; fi; }
lx() { /bin/sh "$L" "$@"; }
table() { mount | LC_ALL=C grep -F "$1"; }
image() { dd if=/dev/zero of="$1" bs=1048576 count=16 2> /dev/null && "$MKE2FS" -q -F -t ext4 -L "$2" "$1"; }   # FILE LABEL
attach() { dk=$(hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage "$1" | awk 'NR == 1 { print $1 }'); [ -n "$dk" ]; }
detach() { hdiutil detach -quiet "$dk"; dk=; }
# platform: 10.9 -- pulling a disk from under macFUSE while it is written panicked the Mac, so no detach here has -force
finish() {
  [ -z "$dk" ] || { diskutil unmount "$dk" > /dev/null 2>&1; hdiutil detach -quiet "$dk"; }
  if table "$W" > /dev/null; then echo "# still mounted, so $W stays: $(table "$W")"; else rm -rf "${W:?}"; fi
}
trap finish EXIT
# platform: MEASURED on 10.9 -- mounted as Café, the table has the name decomposed; renamed to Café while mounted, composed. So test's -ef, the
#   filesystem's own word, says whether two spellings are one mount point
at() { table "$dk on " | LC_ALL=C sed -n 's/^[^ ]* on \(.*\) (macfuse_.*$/\1/p'; }   # where the disk is mounted
rename_to() { # NAME: the volume on $dk, as Finder renames it, and its mount point with it
  sleep 1; out=$(/usr/bin/python -B "$HERE/lib/da-rename.py" "${dk#/dev/}" "$1" 2>&1); rc=$?
  i=0; until [ "$(at)" -ef "/Volumes/$1" ] || [ $i -ge 100 ]; do sleep 0.1; i=$((i + 1)); done
  [ $rc -eq 0 ] && [ "$(at)" -ef "/Volumes/$1" ]; ok $? "renamed to $1 while mounted, its mount point is /Volumes/$1 (rc $rc: $out: $(table "$dk on"))"
}
nfd=$(printf 'Cafe\314\201')
if [ "$path" = cli ]; then
  for v in Café "$nfd" 한글 ガぎ 'Ω豈' plain; do
    image "$W/i.img" "$v" || exit 1
    out=$(lx mount "$W/i.img" 2> "$W/err"); rc=$?
    [ $rc -eq 0 ] && [ "$out" -ef "$V/$v" ] && table " on $out (" > /dev/null; ok $? "$v: the image mounts, and prints the mount table's name (rc $rc: $out: $(tail -n 1 "$W/err"))"
    echo hello > "$V/$v/f" && [ "$(cat "$V/$v/f")" = hello ]; ok $? "$v: and is written and read"
    [ "$(lx status | LC_ALL=C grep -cF "	$out	ext4	rw")" = 1 ] && [ "$(lx status | wc -l | tr -d ' ')" = 2 ]; ok $? "$v: status lists it once"
    out=$(lx unmount "$V/$v" 2>&1); rc=$?; [ $rc -eq 0 ] && ! table "$W" > /dev/null && [ ! -e "$V/$v" ] && [ -z "$(ls "$W/state")" ]; ok $? "$v: unmounts by its mount point as typed (rc $rc: $out)"
    lx mount "$W/i.img" > /dev/null 2>&1; out=$(lx unmount "$W/i.img" 2>&1); rc=$?; [ $rc -eq 0 ] && ! table "$W" > /dev/null; ok $? "$v: and by the image (rc $rc: $out)"
    mkdir "$W/$v"; lx mount "$W/i.img" "$W/$v" > /dev/null 2>&1; rc=$?; out=$(lx unmount "$W/$v" 2>&1); rc2=$?
    [ $rc -eq 0 ] && [ $rc2 -eq 0 ] && ! table "$W" > /dev/null && [ -d "$W/$v" ]; ok $? "$v: a mount point the user names so (rc $rc, unmount $rc2: $out)"
    rmdir "${W:?}/${v:?}"
    # spec: cli/linuxfs cmd_da_mount -- what the bundle's mount program runs, with the mount point as DiskArbitration spells it and as typed
    attach "$W/i.img" || exit 1; mkdir "$W/$v"
    out=$(LINUXFS_DA=1 lx da-mount "$dk" "$W/$v" 2> "$W/err"); rc=$?; [ $rc -eq 0 ] && table "$dk on $out (" > /dev/null; ok $? "$v: da-mount of its disk (rc $rc: $out: $(tail -n 1 "$W/err"))"
    [ "$(lx status | LC_ALL=C grep -cF "$out	ext4	rw")" = 1 ]; ok $? "$v: status lists the disk once"
    out=$(lx unmount "$dk" 2>&1); rc=$?; [ $rc -eq 0 ] && ! table "$dk on" > /dev/null; ok $? "$v: it unmounts by its disk (rc $rc: $out)"
    detach; rmdir "${W:?}/${v:?}"
  done
  # platform: 10.9 -- ps writes some bytes of both names as M^X, so neither its words nor a spelling tells these two apart
  image "$W/1.img" 日本; image "$W/2.img" 日本x日本; lx mount "$W/1.img" > /dev/null 2>&1; lx mount "$W/2.img" > /dev/null 2>&1; echo two > "$V/日本x日本/f"
  [ "$(lx status | wc -l | tr -d ' ')" = 3 ]; ok $? "two look-alikes: both mounted and listed"
  lx unmount "$V/日本" > /dev/null 2>&1; [ "$(table "$W" | wc -l | tr -d ' ')" = 1 ] && [ "$(cat "$V/日本x日本/f")" = two ] && [ "$(lx status | wc -l | tr -d ' ')" = 2 ]; ok $? "unmounting one leaves the other, its files and its record"
  lx unmount "$W/2.img" > /dev/null 2>&1; ! table "$W" > /dev/null; ok $? "which then unmounts by its image"
  # spec: patches/lkl/0024-lklfuse-setvolname.patch, cli/linuxfs records -- renamed by DiskArbitration while this user's lklfuse serves it: the record,
  #       made under the old name, is still that mount's. (in /Volumes, where DiskArbitration moves a mount point with its volume)
  for how in typed disk; do
    image "$W/i.img" names-test && attach "$W/i.img" && mkdir /Volumes/names-test || exit 1
    LINUXFS_DA=1 lx da-mount "$dk" /Volumes/names-test > /dev/null 2>&1; rename_to Café
    [ "$(lx status | LC_ALL=C grep -cF "	$(at)	ext4	rw")" = 1 ] && [ "$(lx status | wc -l | tr -d ' ')" = 2 ]; ok $? "renamed to Café: status has it once, by the new name"
    if [ $how = typed ]; then out=$(lx unmount /Volumes/Café 2>&1); else out=$(lx unmount "$dk" 2>&1); fi; rc=$?
    [ $rc -eq 0 ] && ! table "$dk on" > /dev/null && [ -z "$(ls "$W/state")" ]; ok $? "renamed to Café: it unmounts, by its $how name (rc $rc: $out)"
    detach; rmdir /Volumes/names-test 2> /dev/null
  done
else
  for v in Café 한글 ガぎ; do
    image "$W/i.img" "$v" && attach "$W/i.img" || exit 1
    out=$(diskutil mount "$dk" 2>&1); rc=$?; [ $rc -eq 0 ] && table "$dk on /Volumes/" > /dev/null; ok $? "$v: diskutil mounts it (rc $rc: $out)"
    [ "$(lx status | LC_ALL=C grep -c "	/dev/r*${dk#/dev/}	.*	ext4	rw\$")" = 1 ]; ok $? "$v: status lists it once ($(lx status | tail -n 1))"
    out=$(lx unmount "/Volumes/$v" 2>&1); rc=$?; [ $rc -eq 0 ] && ! table "$dk on" > /dev/null; ok $? "$v: it unmounts by its mount point as typed (rc $rc: $out)"
    diskutil mount "$dk" > /dev/null 2>&1; out=$(lx unmount "$dk" 2>&1); rc=$?; [ $rc -eq 0 ] && ! table "$dk on" > /dev/null; ok $? "$v: and by its disk (rc $rc: $out)"
    detach
  done
  # spec: patches/lkl/0024-lklfuse-setvolname.patch -- renamed while mounted, to an accented name: the mount point follows, and unmount finds it by the new name
  image "$W/i.img" before && attach "$W/i.img" || exit 1
  diskutil mount "$dk" > /dev/null 2>&1; rename_to Café
  [ "$(lx status | LC_ALL=C grep -cF "	$(at)	ext4	rw")" = 1 ]; ok $? "and status says so ($(lx status | tail -n 1))"
  out=$(lx unmount /Volumes/Café 2>&1); rc=$?; [ $rc -eq 0 ] && ! table "$dk on" > /dev/null; ok $? "and it unmounts by the new name as typed (rc $rc: $out)"
  detach
fi
echo "1..$n"; exit $bad
