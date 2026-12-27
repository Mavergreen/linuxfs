#!/bin/sh
# platform: macOS-only -- mounts small Linux image files through macFUSE; as a user, with no sudo
#   usage: listing-darwin.sh IN [FS...]
#          A folder that several programs list while it changes is listed right (tests/lib/listing.py) on each FS (default: ext4
#          btrfs xfs f2fs ntfs exfat vfat apfs), a copy of IN/FS.img or IN/FS.img.gz mounted by `linuxfs mount`. macFUSE gives every
#          opener of a folder the one FUSE handle, so this is where readers can mix each other up. A 32-bit program is
#          checked too. The control, first, is HFS+. LISTING_SECONDS is how long the listers and the changers run against each
#          other each time (default 20); a run cut short, with no "# end" to its output, fails. LISTING_ONLY
#          names some of listing.py's checks. LINUXFS_PREFIX, an unpacked package's usr/local/mavergreen/linuxfs, tests that one,
#          not the installed one; LINUXFS_LKLFUSE that lklfuse. Exit 77 with no arguments or where it cannot run.
#          Only in a throwaway guest, LINUXFS_DISPOSABLE_GUEST=1 (77 anywhere else): never set that on a Mac anyone uses. Programs that
#          change the same names at once on a macFUSE volume can hang in 10.9's kernel, and all who look there after them, until a reboot.
set -u
[ "$(uname -s)" = Darwin ] || { echo "not a Mac -- skipping"; exit 77; }
[ "${LINUXFS_DISPOSABLE_GUEST:-0}" = 1 ] || { echo "programs that race on a macFUSE volume can hang 10.9 in the kernel: runs only where LINUXFS_DISPOSABLE_GUEST=1 says this Mac is a throwaway guest -- skipping"; exit 77; }
[ $# -ge 1 ] || { echo "usage: listing-darwin.sh IN [FS...] -- skipping"; exit 77; }
[ "$(id -u)" != 0 ] || { echo "listing-darwin.sh: run it as a user" >&2; exit 1; }
HERE=$(cd "$(dirname "$0")" && pwd)
IN=$(cd "$1" && pwd) || exit 1
shift
[ $# -gt 0 ] || set -- ext4 btrfs xfs f2fs ntfs exfat vfat apfs
LINUXFS_PREFIX=${LINUXFS_PREFIX:-/usr/local/mavergreen/linuxfs}; export LINUXFS_PREFIX
L=$LINUXFS_PREFIX/bin/linuxfs
[ -x "$L" ] || { echo "no $L -- skipping"; exit 77; }
W=$(mktemp -d /private/tmp/linuxfs-listing.XXXXXX) || exit 1
# spec: cli/linuxfs LINUXFS_DOMAIN -- nothing of this user's linuxfs is read or written: no preferences, records, locks or logs
LINUXFS_DOMAIN=dev.mavergreen.linuxfs.listing-test.$$ LINUXFS_MACHINE_DOMAIN=$W/no-machine-domain
LINUXFS_STATE=$W/state LINUXFS_LOGS=$W/logs LINUXFS_LOCKS=$W/locks
export LINUXFS_DOMAIN LINUXFS_MACHINE_DOMAIN LINUXFS_STATE LINUXFS_LOGS LINUXFS_LOCKS
M=$W/mnt; mkdir "$M"
"$L" prefs APFSWrite on || exit 1
mounted() { mount | grep -qF " on $M ("; }
# platform: Spotlight and Finder open a volume just mounted, and an unmount meanwhile is refused as busy: asked again, never forced
down() {
  i=0
  while mounted && ! "$L" unmount "$M" > "$W/said" 2>&1; do i=$((i + 1)); [ $i -le 20 ] || { cat "$W/said"; return 1; }; sleep 1; done
  if mounted; then return 1; fi
}
# platform: defaults delete on 10.9 -- it leaves an empty plist behind
forget() { defaults delete "$LINUXFS_DOMAIN"; rm -f "$HOME/Library/Preferences/$LINUXFS_DOMAIN.plist"; }
trap 'down; forget; exit 130' INT TERM HUP
listing() { # LABEL FOLDER CHECKS [ARCH]: 1 is a check that failed, and has said so; anything else that is not 0 is listing.py failing
  ${4:+arch "-$4"} /usr/bin/python2.7 -B "$HERE/lib/listing.py" --label "$1" --seconds "${LISTING_SECONDS:-20}" ${3:+--only "$3"} "$2"
  [ $? -le 1 ] || echo "not ok - $1: listing.py ran"
}
all() {
  # platform: HFS+ on 10.9.5 -- a lister that paused near its start while 1200 files went was told the folder ended there, 5 times in 66,
  #           and readdir says EINVAL after a seekdir in a 32-bit program, in an unchanged folder too
  listing "HFS+, the control" "$W/control" "${LISTING_ONLY:-sizes,types,rewind,two,seek,changing,commands}"
  for fs in "$@"; do
    if [ -f "$IN/$fs.img" ]; then cp "$IN/$fs.img" "$W/$fs.img"; else gzip -dc "$IN/$fs.img.gz" > "$W/$fs.img"; fi
    if "$L" mount "$W/$fs.img" "$M" > "$W/said" 2>&1 && mounted; then
      listing "$fs" "$M/listing" "${LISTING_ONLY:-}"
      [ -n "${LISTING_ONLY:-}" ] || listing "$fs, a 32-bit program" "$M/listing32" rewind,pause i386
      if down; then echo "ok - $fs: it unmounts"; else echo "not ok - $fs: it unmounts"; break; fi
    else
      sed 's/^/#   /' "$W/said"; echo "not ok - $fs: it mounts"
    fi
    rm -f "$W/$fs.img"
  done
}
{ all "$@"; echo "# end"; } 2>&1 | awk '/^# end$/ { end = 1; next } /^1\.\./ { next }
  /^(not )?ok/ { t = $0; sub(/^(not )?ok [0-9]* *- /, "", t); bad += /^not/; print (/^not/ ? "not " : "") "ok " ++n " - " t; fflush(); next }
  { print } END { if (!end) print "not ok " ++n " - every check ran"; print "1.." n; exit (bad || !end) }'
bad=$?
forget
if mounted; then echo "# still mounted: $M"; else rm -rf "$W"; fi
exit $bad
