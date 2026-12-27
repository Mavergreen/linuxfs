#!/bin/sh
# platform: host-agnostic -- on the Linux host (build/linux-host.sh, LINUX_HOST_FUSE=1)
#   usage: listing-linux.sh [FS...]
#          A folder that several programs list while it changes is listed right (tests/lib/listing.py) on each FS (default: ext4
#          btrfs xfs f2fs ntfs exfat vfat apfs), through lklfuse and Linux's FUSE, with the listers sharing one handle, as macFUSE
#          has all openers of a folder share one, and then each with its own. The control, first, is a folder of this machine's own
#          (LISTING_CONTROL, default TMPDIR; not a tmpfs, whose places in a folder shift in Linux before 6.6).
#          LISTING_SECONDS is how long the listers and the changers run against each other each time (default 120). LISTING_ONLY
#          names some of listing.py's checks. Filesystems run LISTING_JOBS at a time (default 2); one whose output is cut short,
#          with no "# end", fails. Skips (77) off Linux or without /dev/fuse. LKLFUSE is the program, default
#          /work/gate0-linux/out/lklfuse, built when it is missing.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LKLFUSE=${LKLFUSE:-/work/gate0-linux/out/lklfuse}
SECS=${LISTING_SECONDS:-120} FUSE_UP_SECONDS=${FUSE_UP_SECONDS:-120}
. "$ROOT/tests/lib/fuse-answers.sh"
[ "$(uname -s)" = Linux ] || { echo "listing-linux.sh: Linux host only" >&2; exit 77; }
[ -c /dev/fuse ] || { echo "listing-linux.sh: no /dev/fuse (LINUX_HOST_FUSE=1?)" >&2; exit 77; }
if [ ! -x "$LKLFUSE" ]; then
  log=${TMPDIR:-/tmp}/listing-build.log
  sh "$ROOT/build/build-lkl-linux.sh" "$(dirname "$LKLFUSE")" > "$log" 2>&1 && [ -x "$LKLFUSE" ] ||
    { echo "listing-linux.sh: building lklfuse failed:" >&2; tail -20 "$log" >&2; exit 1; }
fi
[ $# -gt 0 ] || set -- ext4 btrfs xfs f2fs ntfs exfat vfat apfs
. "$ROOT/tests/lib/listing.sh"
listing_args "$@" || exit 1
W=$(mktemp -d "${TMPDIR:-/tmp}/listing.XXXXXX") || exit 1
M=$(mktemp -d /tmp/listing-mnt.XXXXXX) || { rmdir "$W"; exit 1; }
chmod 755 "$M" || { rmdir "$M" "$W"; exit 1; }
C=$(mktemp -d "${LISTING_CONTROL:-${TMPDIR:-/tmp}}/listing-own.XXXXXX") || { rmdir "$M" "$W"; exit 1; }
listing() { # LABEL FOLDER [OPTION]
  l=$1 d=$2; shift 2
  checked_listing python3 -B "$ROOT/tests/lib/listing.py" --label "$l" --seconds "$SECS" ${LISTING_ONLY:+--only "$LISTING_ONLY"} "$@" "$d"
}
both() {
  listing "$1, one handle" "$2/one" --one-handle && listing "$1" "$2/own"
}
new() { # FS IMAGE
  size=256M; [ "$1" != xfs ] || size=320M
  truncate -s "$size" "$2" || return 1
  case $1 in
    ntfs) mkntfs -q -F -Q "$2" ;;
    xfs|btrfs) "mkfs.$1" -q -f "$2" ;;
    ext4) mkfs.ext4 -q -F "$2" ;;
    f2fs) mkfs.f2fs -q "$2" ;;
    exfat|vfat) "mkfs.$1" "$2" ;;
    apfs) mkapfs "$2" ;;
    *) echo "no such filesystem: $1"; false ;;
  esac
}
one() { # FS: its own mount, from nothing
  fs=$1 type=$1 opts=; case $1 in ntfs) type=ntfs3 ;; apfs) opts=readwrite ;; esac
  mkdir "$M/$fs" || return 1
  new "$fs" "$W/$fs.img" > "$W/said.$fs" 2>&1 || { cat "$W/said.$fs"; echo "not ok - $fs: an image"; return 1; }
  "$LKLFUSE" -f -o "type=$type${opts:+,opts=$opts}" "$W/$fs.img" "$M/$fs" > "$W/said.$fs" 2>&1 & p=$!
  fuse_up "$M/$fs" "$p" || { cat "$W/said.$fs"; echo "not ok - $fs: mounted"; return 1; }
  failed=0
  both "$fs" "$M/$fs" || failed=$?
  [ "$failed" != 124 ] || return 1
  fusermount3 -u "$M/$fs" && wait "$p" && rmdir "$M/$fs" || {
    cat "$W/said.$fs"; echo "not ok - $fs: unmounted"; return 1
  }
  echo "ok - $fs: unmounted"
  rm -f "$W/$fs.img" && [ "$failed" = 0 ]
}
{ both control "$C" && echo "# end"; } > "$W/out.0" 2>&1 || { cat "$W/out.0"; exit 1; }
i=0 jobs=
for fs in "$@"; do
  { one "$fs" && echo "# end"; } > "$W/out.$fs" 2>&1 &
  jobs="$jobs $!" i=$((i + 1))
  # shellcheck disable=SC2086
  [ $((i % ${LISTING_JOBS:-2})) != 0 ] || { wait $jobs; jobs=; }
done
# shellcheck disable=SC2086
[ -z "$jobs" ] || wait $jobs
for fs in 0 "$@"; do cat "$W/out.$fs" || echo "not ok - $fs output"; done | awk -v want=$((i + 1)) '/^# end$/ { end++; next }
  /^(not )?ok/ { t = $0; sub(/^(not )?ok [0-9]* *- /, "", t); bad += /^not/; print (/^not/ ? "not " : "") "ok " ++n " - " t; next }
  { print } END { if (end != want) print "not ok " ++n " - every check ran"; print "1.." n; exit (bad || end != want) }' ||
  { echo "# failure, preserved $W $M $C"; exit 1; }
rmdir "$M" && rm -rf "$W" "$C"
