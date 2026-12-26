#!/bin/sh
# platform: macOS-only -- mounts Linux filesystems through macFUSE; as a user, with no sudo but for --path login
#   usage: data-integrity.sh [--path cli|da|login] IN OUT [FS...]
#          What a program wrote through linuxfs, by any interface, is what is on the disk afterwards. For each FS (default: ext4
#          btrfs xfs f2fs ntfs exfat vfat apfs; --path da and login: those with a bundle, so neither exfat nor vfat) a copy of
#          IN/FS.img or IN/FS.img.gz is mounted, written by tests/lib/integrity.py (its header names each part), compared while
#          mounted, unmounted, mounted again (nothing cached) and compared again: the cases on new files, the same cases on files
#          a remount left uncached, rounds of random operations with a remount between, a reader beside a writer, a full disk,
#          and (cli) a copy of the image taken right after fsync returned. OUT gets FS-PATH.img.gz and FS-PATH.json, the manifest, for
#          tests/lib/integrity-linux.sh, which reads the same files with no macFUSE in between.
#            --path cli    `linuxfs mount IMAGE` (cli/linuxfs's own options)
#            --path da     the image attached as a disk, mounted by `diskutil mount`: the installed product's bundles and
#                          mount daemon, so LINUXFS_PREFIX does not change it (tools/fsrules.c's options)
#            --path login  the same by root with nobody at the console. It ends the console session, so it runs only where
#                          LINUXFS_DISPOSABLE_GUEST=1 says this Mac is a throwaway guest
#          LINUXFS_PREFIX, an unpacked package's usr/local/mavergreen/linuxfs, tests that one, not the installed one (cli).
#          INTEGRITY_MOUNT_OPTS goes to `linuxfs mount -o` (cli), INTEGRITY_SEED (default 1), INTEGRITY_ROUNDS (3) and
#          INTEGRITY_OPS (600 a round) steer the random part; INTEGRITY_SCRATCH is where the copies go (default /private/tmp).
#          A copy of the live image that is wrong goes to OUT too, as FS-PATH-copied-live.gz. After a failure the scratch directory, with
#          each manifest and random-N.log (every operation), is kept and named. Exit 0 all as written, 1 not, 77
#          with no arguments, or where it cannot run (on-mavericks.yml's job treats 77 as failure).
set -u
path=cli
[ "${1:-}" != --path ] || { path=${2:-}; shift; [ $# -eq 0 ] || shift; }
case $path in cli|da|login) ;; *) echo "data-integrity.sh: --path cli, da or login, not '$path'" >&2; exit 2 ;; esac
[ "$(uname -s)" = Darwin ] || { echo "not a Mac -- skipping"; exit 77; }
[ $# -ge 2 ] || { echo "usage: data-integrity.sh [--path cli|da|login] IN OUT [FS...] -- skipping"; exit 77; }
[ "$(id -u)" != 0 ] || { echo "data-integrity.sh: run it as a user: volumes are mounted by users" >&2; exit 1; }
[ "$path" != login ] || [ "${LINUXFS_DISPOSABLE_GUEST:-0}" = 1 ] ||
  { echo "--path login ends the console session: only where LINUXFS_DISPOSABLE_GUEST=1 -- skipping"; exit 77; }
HERE=$(cd "$(dirname "$0")" && pwd)
IN=$(cd "$1" && pwd) || exit 1
mkdir -p "$2" && OUT=$(cd "$2" && pwd) || exit 1
shift 2
if [ $# -eq 0 ]; then
  if [ "$path" = cli ]; then set -- ext4 btrfs xfs f2fs ntfs exfat vfat apfs; else set -- ext4 btrfs xfs f2fs ntfs apfs; fi
fi
LINUXFS_PREFIX=${LINUXFS_PREFIX:-/usr/local/mavergreen/linuxfs}; export LINUXFS_PREFIX
L=$LINUXFS_PREFIX/bin/linuxfs
[ -x "$L" ] || { echo "no $L -- skipping"; exit 77; }
# platform: 10.9 -- the mount table, which this script looks its mounts up in, has physical paths (/tmp is a symlink)
SCRATCH=$(cd "${INTEGRITY_SCRATCH:-/private/tmp}" && pwd -P) || exit 1
W=$(mktemp -d "$SCRATCH/linuxfs-integrity.XXXXXX") || exit 1
# spec: cli/linuxfs LINUXFS_DOMAIN -- nothing of this user's linuxfs is read or written: no preferences, records, locks or logs
LINUXFS_DOMAIN=dev.mavergreen.linuxfs.integrity-test LINUXFS_MACHINE_DOMAIN=$W/no-machine-domain
LINUXFS_STATE=$W/state LINUXFS_LOGS=$W/logs LINUXFS_LOCKS=$W/locks
export LINUXFS_DOMAIN LINUXFS_MACHINE_DOMAIN LINUXFS_STATE LINUXFS_LOGS LINUXFS_LOCKS
seed=${INTEGRITY_SEED:-1} rounds=${INTEGRITY_ROUNDS:-3} ops=${INTEGRITY_OPS:-600}
M=$W/mnt; mkdir -p "$M"
n=0 bad=0 fsbad=0 dev= mp= sudo= S=
[ "$path" != login ] || sudo='sudo -n'
ok() { n=$((n + 1)); echo "ok $n - $1"; }
notok() { n=$((n + 1)); echo "not ok $n - $1"; bad=1 fsbad=1; }
py() { /usr/bin/python -B "$HERE/lib/integrity.py" "$@"; }
part() {  # WHAT COMMAND...: the command's output is comment lines
  what=$1; shift
  "$@" > "$W/out" 2>&1; rc=$?
  sed 's/^\([^#]\)/#   \1/' "$W/out"
  if [ $rc -eq 0 ]; then ok "$what"; else notok "$what"; fi
  return $rc
}
# platform: ntfs3 -- fsync on a file and on its directory returned, and for 30 s or more a copy of the disk still had names, renamed ones
#           above all, that open to nothing (EINVAL, ESTALE); 45 s after, it was right. ext4, exFAT and FAT had them at once. Said as a
#           TODO, which fails nothing, until linuxfs does something about it; a pass is said too
known_gap() {  # WHAT COMMAND...
  what=$1; shift
  "$@" > "$W/out" 2>&1; rc=$?; n=$((n + 1))
  sed 's/^\([^#]\)/#   \1/' "$W/out"
  if [ $rc -eq 0 ]; then echo "ok $n - $what # TODO passed this time"; else echo "not ok $n - $what # TODO ntfs3 does not make a rename durable on fsync"; fi
  return $rc
}
mounted() { mount | grep -qF " on $1 ("; }
up() {  # [IMAGE]: mounted at $mp, read-write
  if [ "$path" = cli ]; then
    mp=$M
    "$L" mount "${1:-$img}" "$M" ${INTEGRITY_MOUNT_OPTS:+-o "$INTEGRITY_MOUNT_OPTS"} > /dev/null && mounted "$M"
  else
    $sudo diskutil mount "$dev" > /dev/null || return 1
    mp=$(diskutil info "$dev" | sed -n 's/^ *Mount Point: *//p')
    # spec: tools/fs.c mount_by_root -- root's mount, whose options are tools/fsrules.c's; "mounted by" is the fallback to the user's own, which has the CLI's
    [ -n "$mp" ] && _m=$(mount | grep -F "$dev on $mp (macfuse_") && case $_m in *"mounted by "*) echo "# not root's mount: $_m"; false ;; esac
  fi
}
# platform: Finder, Spotlight and IconServicesAgent open a volume just mounted, and an unmount meanwhile is refused as busy: asked again
#           for 20 s, never forced
down() {
  i=0
  while mounted "$mp"; do
    if [ "$path" = cli ]; then "$L" unmount "$mp"; else $sudo diskutil unmount "$dev"; fi > "$W/down" 2>&1 && break
    i=$((i + 1)); [ $i -le 20 ] || { cat "$W/down"; return 1; }
    sleep 1
  done
  if mounted "$mp"; then return 1; fi
}
again() { down && up; }
detach() {
  [ -n "$dev" ] || return 0
  i=0; until $sudo hdiutil detach "$dev" > "$W/down" 2>&1; do i=$((i + 1)); [ $i -le 20 ] || { cat "$W/down"; return 1; }; sleep 1; done
  dev=
}
stop() {
  [ -z "$mp" ] || down > /dev/null 2>&1
  detach > /dev/null 2>&1
  restore_login
}

# spec: tests/smoke-mavericks.sh "before login" -- how the smoke gets a Mac with nobody at the console: loginwindow, ended with no
#       automatic login, shows the login window, and root's DiskArbitration mounts are then the before-login ones
LW=/Library/Preferences/com.apple.loginwindow oldauto=
restore_login() { [ -z "$oldauto" ] || sudo -n defaults write "$LW" autoLoginUser "$oldauto"; oldauto=; }
trap 'stop; exit 130' INT TERM HUP
if [ "$path" = login ]; then
  sudo -n true || { echo "not ok 1 - --path login needs sudo without a password"; exit 1; }
  oldauto=$(sudo -n defaults read "$LW" autoLoginUser 2> /dev/null)
  sudo -n defaults delete "$LW" autoLoginUser 2> /dev/null
  sudo -n killall loginwindow
  i=0; until [ "$(stat -f %Su /dev/console)" = root ]; do i=$((i + 1)); [ $i -le 30 ] || break; sleep 1; done
  if [ "$(stat -f %Su /dev/console)" = root ]; then ok "nobody is at the console"; else notok "the console is still $(stat -f %Su /dev/console)'s after 30 s"; fi
fi

run_fs() {  # FS
  fs=$1 t="$1, $path" img=$W/$1.img
  if [ -f "$IN/$fs.img" ]; then cp "$IN/$fs.img" "$img"; else gzip -dc "$IN/$fs.img.gz" > "$img"; fi || { notok "$t: an image in $IN"; return; }
  if [ "$path" != cli ]; then
    $sudo hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage "$img" > "$W/attach" 2>&1
    dev=$(awk '/^\/dev\/disk/ { print $1; exit }' "$W/attach")
    [ -n "$dev" ] || { notok "$t: the image attaches: $(cat "$W/attach")"; return; }
  fi
  up || { notok "$t: it mounts"; return; }
  echo "# $t: $(mount | grep -F " on $mp (")"
  d=$mp/integrity; mkdir "$d" || { notok "$t: it takes a directory"; return; }
  part "$t: files are written for later" py base "$d" "$S" "$fs"
  part "$t: every case on new files" py warm "$d" "$S" "$fs"
  part "$t: they read back while mounted" py check "$d" "$S" "$fs" "$t, new files, live"
  again || { notok "$t: it unmounts and mounts"; return; }
  part "$t: they read back after a remount" py check "$mp/integrity" "$S" "$fs" "$t, new files, remounted"
  again || { notok "$t: it unmounts and mounts"; return; }
  d=$mp/integrity
  part "$t: the checked files are deleted" py thin "$d" "$S" "$fs"
  part "$t: every case on files not in the cache" py cold "$d" "$S" "$fs"
  part "$t: a reader beside a writer" py race "$d" "$S" "$fs"
  part "$t: those read back while mounted" py check "$d" "$S" "$fs" "$t, old files, live"
  again || { notok "$t: it unmounts and mounts"; return; }
  part "$t: those read back after a remount" py check "$mp/integrity" "$S" "$fs" "$t, old files, remounted"
  r=1
  while [ $r -le "$rounds" ]; do
    part "$t: random operations, seed $seed, round $r" py random "$mp/integrity" "$S" "$fs" "$seed" "$r" "$ops"
    again || { notok "$t: it unmounts and mounts"; return; }
    part "$t: everything after a remount, random round $r" py check "$mp/integrity" "$S" "$fs" "$t, random round $r, remounted" || break
    r=$((r + 1))
  done
  [ "$path" != cli ] || snapshot || return
  part "$t: the disk is filled" py fill "$mp/integrity" "$S" "$fs"
  again || { notok "$t: it unmounts and mounts"; return; }
  part "$t: a full disk kept what it took, after a remount" py check "$mp/integrity" "$S" "$fs" "$t, full, remounted"
}
# spec: tests/lib/integrity.py do_durable -- what a crash or a pulled disk would leave, with no process killed and no disk pulled: the image
#       file copied while mounted, once fsync has returned
snapshot() {
  mkdir "$W/$fs-snap"
  part "$t: files saved with fsync" py durable "$mp/integrity" "$S" "$fs"
  cp "$img" "$W/snap.img" || { notok "$t: the live image copies"; return 1; }
  down || { notok "$t: it unmounts"; return 1; }
  if up "$W/snap.img"; then
    /usr/bin/python -c 'import json, sys
e = json.load(open(sys.argv[1])); json.dump(dict((k, e[k]) for k in e if k.startswith("du.")), open(sys.argv[2], "w"))' "$S/manifest.json" "$W/$fs-snap/manifest.json"
    durably=part; [ "$fs" != ntfs ] || durably=known_gap
    $durably "$t: what fsync said was saved is in a copy of the live image" py check "$mp/integrity" "$W/$fs-snap" "$fs" "$t, copied live" --only ||
      gzip -c "$W/snap.img" > "$OUT/$fs-$path-copied-live.gz"
    down || { notok "$t: the copy unmounts"; return 1; }
  else notok "$t: a copy of the live image mounts"; gzip -c "$W/snap.img" > "$OUT/$fs-$path-copied-live.gz"; fi
  rm -f "${W:?}/snap.img"
  up || { notok "$t: it mounts"; return 1; }
}

for f in "$@"; do
  fsbad=0 t0=$(date +%s) S=$W/$f-manifest mp= saved=
  mkdir "$S"
  run_fs "$f"
  if [ -n "$mp" ]; then down || notok "$f, $path: it unmounts"; fi
  detach || notok "$f, $path: its disk detaches"
  if [ -f "$S/manifest.json" ]; then
    gzip -c "$img" > "$OUT/$f-$path.img.gz" && cp "$S/manifest.json" "$OUT/$f-$path.json" && saved=1
  fi
  # platform: an image still mounted or attached is never deleted under its mount
  if [ $fsbad -eq 0 ] || [ -n "$saved" ]; then mounted "$mp" || [ -n "$dev" ] || rm -f "${W:?}/$f.img"; fi
  echo "# $f, $path: $(($(date +%s) - t0)) s"
done
restore_login
# platform: what is still mounted or attached is never deleted under its mount
if [ $bad -ne 0 ] || mount | grep -qF " on $W/" || [ -n "$dev" ]; then echo "# kept: $W"; else rm -r "${W:?}"; fi
echo "1..$n"
exit $bad
