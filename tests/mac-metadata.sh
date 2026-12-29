#!/bin/sh
# platform: macOS-only -- mounts Linux filesystems through macFUSE, and small HFS+, FAT and exFAT images; as a user, with no sudo
#   usage: mac-metadata.sh [--path cli|da] IN [FS...]
#          Mac file metadata on each FS (default: ext4 btrfs xfs f2fs ntfs exfat vfat apfs; --path da: those with a bundle, so neither
#          exfat nor vfat) against HFS+: resource forks, attributes, Finder Info, file flags, ownership and modes, by each call and
#          each of 10.9's copiers, the Finder too in a login session, and on a full disk. tests/lib/mac-metadata.py has the rows, and
#          tests/lib/mac-metadata.table every difference allowed. exfat and vfat may also do what Mac OS X's own drivers do. A copy of
#          IN/FS.img or IN/FS.img.gz (under 512 MB) is mounted, by `linuxfs mount` (cli) or, attached, by `diskutil mount` (da: the
#          installed product's bundles, whatever LINUXFS_PREFIX says).
#          LINUXFS_PREFIX, an unpacked package's usr/local/mavergreen/linuxfs, tests that one, not the installed one (cli).
#          LINUXFS_METADATA_EVIDENCE archives failed, detached images and output for guest copyback.
#          Exit 0 all as HFS+ or as the table, 1 not, 77 with no arguments or where it cannot run.
set -u
path=cli
[ "${1:-}" != --path ] || { path=${2:-}; shift; [ $# -eq 0 ] || shift; }
case $path in cli|da) ;; *) echo "mac-metadata.sh: --path cli or da, not '$path'" >&2; exit 2 ;; esac
[ "$(uname -s)" = Darwin ] || { echo "not a Mac -- skipping"; exit 77; }
[ $# -ge 1 ] || { echo "usage: mac-metadata.sh [--path cli|da] IN [FS...] -- skipping"; exit 77; }
[ "$(id -u)" != 0 ] || { echo "mac-metadata.sh: run it as a user: volumes are mounted by users" >&2; exit 1; }
HERE=$(cd "$(dirname "$0")" && pwd)
IN=$(cd "$1" && pwd) || exit 1
shift
if [ $# -eq 0 ]; then
  if [ "$path" = cli ]; then set -- ext4 btrfs xfs f2fs ntfs exfat vfat apfs; else set -- ext4 btrfs xfs f2fs ntfs apfs; fi
fi
LINUXFS_PREFIX=${LINUXFS_PREFIX:-/usr/local/mavergreen/linuxfs}; export LINUXFS_PREFIX
L=$LINUXFS_PREFIX/bin/linuxfs
[ -x "$L" ] || { echo "no $L -- skipping"; exit 77; }
W=$(mktemp -d /private/tmp/linuxfs-metadata.XXXXXX) || exit 1
# spec: cli/linuxfs LINUXFS_DOMAIN -- nothing of this user's linuxfs is read or written: no preferences, records, locks or logs
LINUXFS_DOMAIN=dev.mavergreen.linuxfs.metadata-test LINUXFS_MACHINE_DOMAIN=$W/no-machine-domain
LINUXFS_STATE=$W/state LINUXFS_LOGS=$W/logs LINUXFS_LOCKS=$W/locks
export LINUXFS_DOMAIN LINUXFS_MACHINE_DOMAIN LINUXFS_STATE LINUXFS_LOGS LINUXFS_LOCKS
n=0 bad=0 keep=0 dev= mp= target_mp= controls=
ok() { n=$((n + 1)); echo "ok $n - $1"; }
notok() { n=$((n + 1)); echo "not ok $n - $1"; bad=1; }
mounted() { mount | grep -qF " on $1 ("; }
# platform: Finder, Spotlight and IconServicesAgent open a volume just mounted, and an unmount meanwhile is refused as busy: asked again
#           for 20 s, never forced
tries() { i=0; until "$@" > "$W/down" 2>&1; do i=$((i + 1)); [ $i -le 20 ] || { cat "$W/down"; return 1; }; sleep 1; done; }
control() {  # NAME SIZE FILESYSTEM: a small volume of Mac OS X's own at $W/NAME
  mkdir "$W/$1"
  hdiutil create -quiet -size "$2" -fs "$3" -layout NONE -volname "$1" "$W/$1.dmg" &&
    hdiutil attach -quiet -nobrowse -mountpoint "$W/$1" "$W/$1.dmg" && mounted "$W/$1" && controls="$controls $1" && return
  notok "a control volume, $3, mounts"; return 1
}
down() {
  if [ -n "$mp" ] && mounted "$mp"; then
    if [ "$path" = cli ]; then tries "$L" unmount "$mp"; else tries diskutil unmount "$dev"; fi || return 1
  fi
  mp=
  [ -z "$dev" ] || { tries hdiutil detach "$dev" && dev=; }
}
detached() {
  [ -z "$dev" ] && mount > "$W/mounts-now" &&
    { [ -z "$target_mp" ] || ! grep -qF " on $target_mp (" "$W/mounts-now"; }
}
finish() {
  status=$?
  down || status=1
  for c in $controls; do tries hdiutil detach "$W/$c" || status=1; done
  if [ "$keep" = 1 ] && [ -n "${LINUXFS_METADATA_EVIDENCE:-}" ]; then
    mkdir -p "$LINUXFS_METADATA_EVIDENCE" || :
    for f in up down out; do
      [ ! -f "$W/$f" ] || cp "$W/$f" "$LINUXFS_METADATA_EVIDENCE/${fs:-setup}-$path-$f.log" || :
    done
    # A still-mounted backing image can change during copying. Preserve it
    # only after every mount and disk-image attachment has gone away.
    if [ -n "${img:-}" ] && [ -f "$img" ] && detached; then
      preserve_failed || :
    fi
  fi
  # platform: what is still mounted or attached is never deleted under its mount
  mount > "$W/mounts-end" || { status=1; keep=1; }
  if grep -qF " on $W/" "$W/mounts-end" || [ -n "$dev" ]; then status=1; keep=1; fi
  if [ "$keep" = 1 ]; then echo "# failure or mount remains, so $W stays"; else rm -rf "${W:?}" || status=1; fi
  trap - EXIT
  exit "$status"
}
preserve_failed() {
  detached || { keep=1; echo "# image still mounted or attached; not copied"; return 1; }
  if [ -z "${LINUXFS_METADATA_EVIDENCE:-}" ]; then
    keep=1; echo "# failing image retained at $img"; return 0
  fi
  d=$LINUXFS_METADATA_EVIDENCE
  if mkdir -p "$d" && gzip -9c "$img" > "$d/$fs-$path.img.gz" && cp "$W/out" "$d/$fs-$path.out"; then
    digest=$(shasum -a 256 "$img") || { keep=1; return 1; }
    printf '%s\n' "${digest%% *}" > "$d/$fs-$path.sha256" || { keep=1; return 1; }
    echo "# failing image and output archived in $d/$fs-$path"
    return 0
  fi
  keep=1
  return 1
}
trap finish EXIT
trap 'exit 130' INT TERM HUP

control hfs 24m HFS+ || exit 1
finder=
if [ "$(launchctl managername 2> /dev/null)" = Aqua ]; then finder=--finder; else echo "# no login session: the Finder's rows are not run"; fi
[ -n "$finder" ] || [ "${LINUXFS_DISPOSABLE_GUEST:-0}" != 1 ] || notok "the guest has a login session, for the Finder's rows"

for fs in "$@"; do
  img=$W/$fs.img apple=
  : > "$W/out" || exit 1
  case $fs in
    exfat) control exfat 24m ExFAT && apple=--apple=$W/exfat ;;
    vfat) control fat 40m 'MS-DOS FAT32' && apple=--apple=$W/fat ;;
  esac
  if [ -f "$IN/$fs.img" ]; then cp "$IN/$fs.img" "$img"; else gzip -dc "$IN/$fs.img.gz" > "$img"; fi || { notok "$fs, $path: an image in $IN"; continue; }
  if [ "$path" = cli ]; then
    mp=$W/mnt-$fs; mkdir "$mp"
    "$L" mount "$img" "$mp" > "$W/up" 2>&1
  else
    dev=$(hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage "$img" | awk '/^\/dev\/disk/ { print $1; exit }')
    diskutil mount "$dev" > "$W/up" 2>&1
    mp=$(diskutil info "$dev" | sed -n 's/^ *Mount Point: *//p')
  fi
  target_mp=$mp
  if [ -z "$mp" ] || ! mounted "$mp"; then
    notok "$fs, $path: it mounts: $(cat "$W/up")"
    down || { keep=1; exit 1; }
    cp "$W/up" "$W/out" || { keep=1; exit 1; }
    preserve_failed || notok "$fs, $path: failing image could not be archived"
    continue
  fi
  echo "# $fs, $path: $(mount | grep -F " on $mp (")"
  /usr/bin/python -B "$HERE/lib/mac-metadata.py" --fill ${finder:+"$finder"} ${apple:+"$apple"} "$W/hfs" "$mp" "$HERE/lib/mac-metadata.table" "$fs" > "$W/out"; rc=$?
  sed 's/^\([^#]\)/#   \1/' "$W/out"
  if [ $rc -eq 0 ]; then ok "$fs, $path: Mac metadata as on HFS+, or as the table says"; else notok "$fs, $path: Mac metadata as on HFS+, or as the table says (exit $rc)"; fi
  if down; then
    if [ "$rc" -ne 0 ]; then preserve_failed || notok "$fs, $path: failing image could not be archived"; fi
    [ "$keep" = 1 ] || rm -f "${W:?}/$fs.img"
  else keep=1; notok "$fs, $path: it unmounts"; exit 1; fi
done
echo "1..$n"
exit $bad
