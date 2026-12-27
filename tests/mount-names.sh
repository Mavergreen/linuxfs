#!/bin/sh
# platform: macOS-only -- mounts Linux filesystems through macFUSE; as a user, with no sudo
#   usage: mount-names.sh cli|da
#          A volume whose name the Mac spells its own way (`Café` decomposed, Hangul, kana with a dakuten) mounts, is in `linuxfs status`,
#          and unmounts by its mount point as anyone may type it, by its image or by its disk; of two mounts, only the one asked for, though
#          another volume covers it or its folder was moved; and a volume whose lklfuse is stopped does not hold linuxfs up.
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
n=0 bad=0 dk= stopped=
ok() { n=$((n + 1)); if [ "$1" = 0 ]; then echo "ok $n - $2"; else echo "not ok $n - $2"; bad=1; fi; }
lx() { /bin/sh "$L" "$@"; }
table() { mount | LC_ALL=C grep -F "$1"; }
image() { dd if=/dev/zero of="$1" bs=1048576 count=16 2> /dev/null && "$MKE2FS" -q -F -t ext4 -L "$2" "$1"; }   # FILE LABEL
attach() { dk=$(hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage "$1" | awk 'NR == 1 { print $1 }'); [ -n "$dk" ]; }
detach() { hdiutil detach -quiet "$dk"; dk=; }
# platform: 10.9 -- pulling a disk from under macFUSE while it is written panicked the Mac, so no detach here has -force
finish() {
  [ -z "$stopped" ] || kill -CONT "$stopped" 2> /dev/null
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
  # spec: cli/linuxfs unmount_id -- the name in the mount table is not one mount's alone: another volume may cover the mount point, or its folder was
  #       moved and the old path mounted again. The wrong volume is never unmounted, nor the record of one still mounted deleted
  id_of() { table "linuxfs@$1 on " > /dev/null; }   # IMAGE: is it mounted
  rows() { lx status | LC_ALL=C grep -cF "	$W/$1	"; }   # IMAGE: its lines in status
  image "$W/1.img" one; image "$W/2.img" two; image "$W/3.img" three
  hdiutil create -quiet -size 8m -fs HFS+ -volname cover -type UDIF "$W/cover.dmg" || exit 1
  lx mount "$W/1.img" > /dev/null 2>&1; dk=$(hdiutil attach -nobrowse -mountpoint "$V/one" "$W/cover.dmg" | awk 'NR == 1 { print $1 }')
  for how in "$W/1.img" "--force $W/1.img"; do
    out=$(lx unmount $how 2>&1); rc=$?
    [ $rc -ne 0 ] && table "$dk" > /dev/null && id_of 1.img && [ "$(rows 1.img)" = 1 ] && case $out in *"$dk"*) true ;; *) false ;; esac
    ok $? "covered by another volume: unmount ${how%%/*}IMAGE unmounts neither, names the volume in the way, and keeps the record (rc $rc: $out)"
  done
  hdiutil detach -quiet "$dk"; dk=; lx unmount "$W/1.img" > /dev/null 2>&1; rc=$?; [ $rc -eq 0 ] && ! table "$W" > /dev/null && [ -z "$(ls "$W/state")" ]; ok $? "uncovered, it unmounts (rc $rc)"
  for how in "" --force; do
    mkdir -p "$W/a/mp"; lx mount "$W/1.img" "$W/a/mp" > /dev/null 2>&1; mv "$W/a" "$W/b"; mkdir -p "$W/a/mp"; lx mount "$W/2.img" "$W/a/mp" > /dev/null 2>&1
    out=$(lx unmount $how "$W/1.img" 2>&1); rc=$?
    [ $rc -ne 0 ] && id_of 1.img && id_of 2.img && [ "$(rows 1.img)$(rows 2.img)" = 11 ] && case $out in *linuxfs@2.img*) true ;; *) false ;; esac
    ok $? "its folder moved and the old path mounted again: unmount $how IMAGE unmounts neither, and says what is there (rc $rc: $out)"
    out=$(lx mount "$W/3.img" "$W/b/mp" 2>&1); rc=$?; [ $rc -ne 0 ] && ! id_of 3.img; ok $? "nothing mounts over it where it is now (rc $rc: $out)"
    out=$(lx unmount $how "$W/b/mp" 2>&1); rc=$?; [ $rc -eq 0 ] && ! id_of 1.img && id_of 2.img && [ "$(rows 1.img)$(rows 2.img)" = 01 ]; ok $? "$how: it unmounts by where it is now, and only it (rc $rc: $out)"
    out=$(lx unmount "$W/a/mp" 2>&1); rc=$?; [ $rc -eq 0 ] && ! table "$W" > /dev/null && [ -z "$(ls "$W/state")" ]; ok $? "$how: and the other by the old path (rc $rc: $out)"
    rmdir "$W/a/mp" "$W/a" "$W/b/mp" "$W/b"
  done
  # platform: MEASURED on 10.9 -- with a lklfuse that is stopped, stat of its mount point, unmount(2) with or without MNT_FORCE, diskutil unmount and
  #   lsof block, beyond SIGKILL, until it runs again or macFUSE gives the volume up, 121 s after the first request nobody answered. So each
  #   command here has a limit well under that, and starts with the lklfuse freshly stopped. diskutil, beside
  #   a stopped volume, took 15 s to unmount another, or failed after 30 s with nothing open on it: so there either is right, if linuxfs says which
  told() { if id_of "$1"; then [ $rc -eq 1 ] && [ "$(rows "$1")" = 1 ]; else [ $rc -eq 0 ] && [ "$(rows "$1")" = 0 ]; fi; }   # IMAGE, after its unmount
  within() { # SECONDS COMMAND...: sets rc (124: it still ran) and out
    [ -z "$stopped" ] || { kill -CONT "$stopped"; sleep 1; kill -STOP "$stopped"; }
    end=$(($(date +%s) + $1)); shift; "$@" > "$W/within" 2>&1 9>&- & p=$!   # (9: held open below by this shell alone)
    while kill -0 $p 2> /dev/null && [ "$(date +%s)" -le $end ]; do sleep 0.1; done
    if kill -0 $p 2> /dev/null; then rc=124; else wait $p; rc=$?; fi; out=$(cat "$W/within")
  }
  image "$W/1.img" Café; image "$W/2.img" Café; lx mount "$W/1.img" > /dev/null 2>&1; lx mount "$W/3.img" > /dev/null 2>&1
  stopped=$(lx status | LC_ALL=C awk -F'\t' -v s="$W/1.img" '$2 == s { print $1 }')
  if [ -n "$stopped" ] && kill -STOP "$stopped"; then r=0; else r=1; stopped=; fi; ok $r "one volume's lklfuse is stopped"
  within 5 /bin/sh "$L" status; [ $rc -eq 0 ] && [ "$(LC_ALL=C grep -c "	ext4	rw\$" "$W/within")" = 2 ]; ok $? "stopped: status answers (rc $rc)"
  for how in "$V/Café" "$V/$nfd" "$W/1.img" "$V/Café/f"; do
    for f in "" --force; do
      within 25 /bin/sh "$L" unmount $f "$how"; [ $rc -eq 1 ] && id_of 1.img && case $out in *"does not answer"*) true ;; *) false ;; esac; ok $? "stopped: unmount $f ${how#"$W/"} refuses, and says why (rc $rc: $out)"
    done
  done
  case $out in *"kill -9 "*) r=1 ;; *) r=0 ;; esac; ok $r "stopped: a path inside it names no program to end ($out)"
  within 25 /bin/sh "$L" unmount "$W/1.img"; case $out in *"kill -9 $stopped"*) r=0 ;; *) r=1 ;; esac; ok $r "stopped: by its image, the program to end is named ($out)"
  within 25 /bin/sh "$L" mount "$W/2.img"; [ $rc -eq 0 ] && [ "$(cat "$W/within")" -ef "$V/Café 1" ]; ok $? "stopped: an image of the same name mounts beside it (rc $rc: $out)"
  within 25 /bin/sh "$L" mount "$W/2.img" "$V/Café"; [ $rc -ne 0 ] && [ $rc -ne 124 ]; ok $? "stopped: and not over it (rc $rc: $out)"
  within 25 /bin/sh "$L" mount "$V/Café/x.img"; [ $rc -ne 0 ] && [ $rc -ne 124 ]; ok $? "stopped: an image inside it is refused (rc $rc: $out)"
  within 60 /bin/sh "$L" unmount "$W/2.img"; told 2.img; ok $? "stopped: another volume unmounts by its image, or linuxfs says it did not (rc $rc: $out)"
  exec 9> "$V/three/held"; within 100 /bin/sh "$L" unmount "$V/three"; exec 9>&-; [ $rc -eq 1 ] && id_of 3.img && [ "$(rows 3.img)" = 1 ]; ok $? "stopped: another, busy, still fails in time (rc $rc: $out)"
  within 60 /bin/sh "$L" unmount "$V/three"; told 3.img; ok $? "stopped: and by its mount point once nothing holds it (rc $rc: $out)"
  [ -z "$stopped" ] || kill -CONT "$stopped"; sleep 2
  id_of 1.img && [ "$(rows 1.img)" = 1 ]; ok $? "running again: the volume and its record are still there"
  for i in 2 3; do ! id_of $i.img || lx unmount "$W/$i.img" > "$W/err" 2>&1; ! id_of $i.img && [ "$(rows $i.img)" = 0 ]; ok $? "running again: volume $i is unmounted, or unmounts now ($(cat "$W/err"))"; done
  # platform: MEASURED on 10.9 -- the mount of a lklfuse that was killed stays in the table, and unmounts
  [ -z "$stopped" ] || kill -9 "$stopped"; stopped=; sleep 1; [ "$(rows 1.img)" = 1 ]; ok $? "killed: its mount is still listed, by its image"
  within 25 /bin/sh "$L" unmount "$W/1.img"; [ $rc -eq 0 ] && ! table "$W" > /dev/null && [ -z "$(ls "$W/state")" ] && [ -z "$(ls "$V")" ]; ok $? "killed: and unmounts by it; record and folder go (rc $rc: $out)"
  # spec: tools/probe.c print_name -- the table's lines cannot say a tab
  tabbed=$(printf 'ta\tb'); mkdir "$W/$tabbed"; out=$(lx mount "$W/3.img" "$W/$tabbed" 2>&1); rc=$?; [ $rc -ne 0 ] && ! table "$W" > /dev/null; ok $? "a mount point with a tab in its name is refused before anything mounts (rc $rc: $out)"
  if table "$W" > /dev/null; then umount "$W/$tabbed"; fi; rmdir "$W/$tabbed"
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
  # spec: cli/linuxfs unmount_id -- another volume on top of the one DiskArbitration mounted: neither is unmounted
  hdiutil create -quiet -size 8m -fs HFS+ -volname cover -type UDIF "$W/cover.dmg" && image "$W/i.img" covered && attach "$W/i.img" || exit 1
  diskutil mount "$dk" > /dev/null 2>&1; top=$(hdiutil attach -nobrowse -mountpoint "$(at)" "$W/cover.dmg" | awk 'NR == 1 { print $1 }')
  for f in "" --force; do
    out=$(lx unmount $f "$dk" 2>&1); rc=$?; [ $rc -eq 1 ] && table "$dk on" > /dev/null && table "$top" > /dev/null && case $out in *"$top"*) true ;; *) false ;; esac; ok $? "covered: unmount $f DISK unmounts neither, and names the volume in the way (rc $rc: $out)"
  done
  [ -z "$top" ] || hdiutil detach -quiet "$top"
  out=$(lx unmount "$dk" 2>&1); rc=$?; [ $rc -eq 0 ] && ! table "$dk on" > /dev/null; ok $? "uncovered, it unmounts (rc $rc: $out)"
  detach
  # spec: patches/lkl/0024-lklfuse-setvolname.patch -- renamed while mounted, to an accented name: the mount point follows, and unmount finds it by the new name
  image "$W/i.img" before && attach "$W/i.img" || exit 1
  diskutil mount "$dk" > /dev/null 2>&1; rename_to Café
  [ "$(lx status | LC_ALL=C grep -cF "	$(at)	ext4	rw")" = 1 ]; ok $? "and status says so ($(lx status | tail -n 1))"
  out=$(lx unmount /Volumes/Café 2>&1); rc=$?; [ $rc -eq 0 ] && ! table "$dk on" > /dev/null; ok $? "and it unmounts by the new name as typed (rc $rc: $out)"
  detach
fi
echo "1..$n"; exit $bad
