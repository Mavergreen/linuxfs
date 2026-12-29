#!/bin/sh
# platform: macOS-only -- mounts small Linux image files through macFUSE; as a user, with no sudo but for --path login
#   usage: model-darwin.sh [--path cli|da|login] IN [FS...]
#          Several programs at once, against a model (tests/lib/fsmodel.py; tests/model-linux.sh does the same on Linux's FUSE), on each
#          FS (default: ext4 btrfs xfs f2fs ntfs exfat vfat apfs; da and login: neither exfat nor vfat), a copy of IN/FS.img or IN/FS.img.gz:
#          every operation in tests/regressions/model, then random ones from tests/seeds/model and one seed from the commit, then a
#          volume filled to the brim, worked on, emptied and reused; each with remounts. The control, first, is this Mac's own HFS+: what
#          a Mac program is promised.
#            --path cli    `linuxfs mount IMAGE`, on a folder whose name has a space, an accent and Hangul
#            --path da     the image attached as a disk, mounted by `diskutil mount` in /Volumes: the installed bundles and mount daemon
#            --path login  the same by root with nobody at the console (tests/lib/no-login.sh)
#          Only in a throwaway guest, LINUXFS_DISPOSABLE_GUEST=1: never set that on a Mac anyone uses. Programs that race on a macFUSE
#          volume can hang 10.9 in the kernel. Elsewhere MODEL_PROCS=1 runs what one program can do, and says which files need more.
#          MODEL_ONLY is one of regressions, random, full. MODEL_SEEDS is another file of seeds, MODEL_OPS operations for each
#          (default 2000), MODEL_COMMIT the commit (default GITHUB_SHA, or HEAD), MODEL_OUT where a failing seed's operations go (default: the
#          current folder). MODEL_ALSO, a command, runs after each seed with an empty folder of the volume as its last argument, and must exit 0.
#          model-darwin.sh minimize IN FS FILE.ops NEW.ops   (cli) the fewest of FILE.ops's operations that still fail so, on a new volume
#          each time. LINUXFS_PREFIX, an unpacked package's usr/local/mavergreen/linuxfs, tests that one, not the installed one (cli); LINUXFS_CLI,
#          LINUXFS_LKLFUSE and LINUXFS_PROBE those programs. A run cut short, with no "# end", fails. Exit 77 with no arguments or
#          where it cannot run.
set -u
path=cli
[ "${1:-}" != --path ] || { path=${2:-}; shift; [ $# -eq 0 ] || shift; }
case $path in cli|da|login) ;; *) echo "model-darwin.sh: --path cli, da or login, not '$path'" >&2; exit 2 ;; esac
mounted() { mount | grep -qF " on $1 ("; }
table() { mount | sed -n "s|^$dev on \\(.*\\) (macfuse.*|\\1|p"; }
up() { # mounts the volume; sets mp
  if [ "$path" = cli ]; then
    mp=$W/$MNT; "$L" mount "$W/img" "$mp" -o "${MODEL_MOUNT_OPTS:-noatime}" > "$W/said" 2>&1 && mounted "$mp"
  else
    dev=$(cat "$W/dev"); $sudo diskutil mount "$dev" > "$W/said" 2>&1 || return 1
    mp=$(table); [ -n "$mp" ]
  fi || { cat "$W/said"; return 1; }
}
# platform: Spotlight and Finder open a volume just mounted, and an unmount meanwhile is refused as busy: asked again, never forced
down() {
  i=0
  while if [ "$path" = cli ]; then mp=$W/$MNT; mounted "$mp"; else dev=$(cat "$W/dev"); [ -n "$(table)" ]; fi; do
    if [ "$path" = cli ]; then "$L" unmount "$mp"; else $sudo diskutil unmount "$dev"; fi > "$W/said" 2>&1 && continue
    i=$((i + 1)); [ $i -le 20 ] || { cat "$W/said"; return 1; }; sleep 1
  done
}
put() { # IMAGE: a copy of it, or of IMAGE.gz, as this run's volume; attached, where that is how it mounts
  if [ -f "$1" ]; then cp "$1" "$W/img"; else gzip -dc "$1.gz" > "$W/img"; fi || return 1
  [ "$path" != cli ] || return 0
  hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage "$W/img" > "$W/said" 2>&1
  awk '/^\/dev\/disk/ { print $1; exit }' "$W/said" > "$W/dev"
  [ -s "$W/dev" ] || { cat "$W/said"; return 1; }
}
detach() {
  [ -s "$W/dev" ] || return 0
  # platform: 10.9 -- pulling a disk from under macFUSE while it is written panicked the Mac, so no detach here has -force
  i=0; until hdiutil detach "$(cat "$W/dev")" > "$W/said" 2>&1; do i=$((i + 1)); [ $i -le 20 ] || { cat "$W/said"; return 1; }; sleep 1; done
  rm -f "$W/dev"
}
# platform: HFS+ and the mount table keep a name decomposed; test -ef and the mount table see one folder, a grep for the name does not
MNT=$(printf 'two words Café 한글\n' | /usr/bin/iconv -f UTF-8 -t UTF-8-MAC 2>/dev/null)
if [ "${MODEL_W:-}" ]; then
  W=$MODEL_W L=$MODEL_L sudo=$MODEL_SUDO
  case ${1:-} in
    remount) down && up; exit ;;
    # platform: MEASURED on 10.9 -- the mount of a lklfuse that was killed unmounts, also one that hung
    # platform: and macFUSE gives up one that does not answer after 121 s; root's lklfuse (da, login) cannot be killed here
    renew) if [ "$path" = cli ]; then for p in "$W"/state/*; do [ ! -f "$p" ] || kill -9 "${p##*/}" 2>/dev/null; done; else sleep 130; fi
      down && detach && put "$2" && up; exit ;;
  esac
fi
[ "$(uname -s)" = Darwin ] || { echo "not a Mac -- skipping"; exit 77; }
[ $# -ge 1 ] || { echo "usage: model-darwin.sh [--path cli|da|login] IN [FS...] -- skipping"; exit 77; }
[ "$(id -u)" != 0 ] || { echo "model-darwin.sh: run it as a user" >&2; exit 1; }
[ "${LINUXFS_DISPOSABLE_GUEST:-0}" = 1 ] || [ "${MODEL_PROCS:-}" = 1 ] || { echo "programs that race on a macFUSE volume can hang 10.9 in the kernel: runs only where LINUXFS_DISPOSABLE_GUEST=1 says this Mac is a throwaway guest, or with MODEL_PROCS=1 -- skipping"; exit 77; }
HERE=$(cd "$(dirname "$0")" && pwd)
less=; [ "$1" != minimize ] || { less=$3 from=$4 to=$5; set -- "$2"; }
IN=$(cd "$1" && pwd) || exit 1
shift
if [ $# -eq 0 ]; then
  if [ "$path" = cli ]; then set -- ext4 btrfs xfs f2fs ntfs exfat vfat apfs; else set -- ext4 btrfs xfs f2fs ntfs apfs; fi
fi
LINUXFS_PREFIX=${LINUXFS_PREFIX:-/usr/local/mavergreen/linuxfs}; export LINUXFS_PREFIX
L=${LINUXFS_CLI:-$LINUXFS_PREFIX/bin/linuxfs}
[ -x "$L" ] || { echo "no $L -- skipping"; exit 77; }
W=$(mktemp -d /private/tmp/linuxfs-model.XXXXXX) || exit 1
# spec: cli/linuxfs LINUXFS_DOMAIN -- nothing of this user's linuxfs is read or written: no preferences, records, locks or logs
LINUXFS_DOMAIN=dev.mavergreen.linuxfs.model-test LINUXFS_MACHINE_DOMAIN=$W/no-machine-domain
LINUXFS_STATE=$W/state LINUXFS_LOGS=$W/logs LINUXFS_LOCKS=$W/locks
export LINUXFS_DOMAIN LINUXFS_MACHINE_DOMAIN LINUXFS_STATE LINUXFS_LOGS LINUXFS_LOCKS
sudo=; [ "$path" != login ] || sudo='sudo -n'
MODEL_W=$W MODEL_L=$L MODEL_SUDO=$sudo; export MODEL_W MODEL_L MODEL_SUDO
mkdir "$W/$MNT" "$W/control"; OUT=${MODEL_OUT:-$PWD}; mkdir -p "$OUT"
if [ "${MODEL_GUEST_PUSH:-0}" = 1 ]; then
  [ "$path" = cli ] && [ "${LINUXFS_DISPOSABLE_GUEST:-0}" = 1 ] && [ -n "${MODEL_KEEP:-}" ] ||
    { echo 'model-darwin.sh: guest image evidence needs a disposable CLI guest and MODEL_KEEP' >&2; exit 1; }
  mkdir -p "$MODEL_KEEP" || exit 1
  [ -z "$(ls -A "$MODEL_KEEP")" ] || { echo 'model-darwin.sh: MODEL_KEEP already has evidence' >&2; exit 1; }
fi
SHA=${MODEL_COMMIT:-${GITHUB_SHA:-$(git -C "$HERE" rev-parse HEAD 2>/dev/null)}}
trap 'down; detach; exit 130' INT TERM HUP
# spec: tests/lib/fsmodel.py -- 1 is a check that failed, and has said so; 4 too, but the volume may be past use, and what follows gets a new one;
#       anything else that is not 0 is fsmodel.py itself failing
model() { # COMMAND FS [ARGUMENT...]
  c=$1 f=$2; shift 2
  manifests=
  if [ "${MODEL_GUEST_PUSH:-0}" = 1 ] && [ "$w" = mac-cli-ext4 ]; then
    case $c in
      run|replay)
        manifests=$MODEL_KEEP/manifests/$w
        mkdir -p "$manifests" || { echo "not ok - $w: manifest output directory"; return 1; }
        before=$(find "$manifests" -name '*.json' | wc -l)
        set -- --manifest "$manifests" "$@" ;;
    esac
  fi
  /usr/bin/python2.7 -B "$HERE/lib/fsmodel.py" "$c" --fs "$f" --where "$w" --out "$OUT" --limit "${MODEL_LIMIT:-300}" "$@"
  rc=$?
  if [ "$rc" -eq 0 ] && [ -n "$manifests" ]; then
    after=$(find "$manifests" -name '*.json' | wc -l)
    [ "$after" -gt "$before" ] || echo "not ok - $w: $c produced no checked manifest"
  fi
  case $rc in
    0|1) ;;
    4) [ "$w" = mac-control ] || /bin/sh "$HERE/model-darwin.sh" --path "$path" renew "$IN/$f.img" || echo "not ok - $f, $w: a new volume" ;;
    *) echo "not ok - $f, $w: fsmodel.py $c ran" ;;
  esac
}
want() { case ${MODEL_ONLY:-$1} in "$1") ;; *) false ;; esac; }
all() { # FS FOLDER [ARGUMENT...]
  f=$1 d=$2; shift 2
  if want regressions; then for r in "$HERE"/regressions/model/*.ops; do
    [ -f "$r" ] || continue
    if [ "${MODEL_PROCS:-3}" = 1 ] && ! grep -q '^{.*"procs": 1}' "$r"; then echo "# not run, as it needs two programs: ${r##*/}"; continue; fi
    model replay "$f" --procs 1 "$@" "$d" "$r"
  done; fi
  # MODEL_AROUND is an explicit diagnostic bypass of known faults, never the release default.
  # shellcheck disable=SC2086 # an option and its value
  ! want random || model run "$f" ${MODEL_AROUND:+--around "$MODEL_AROUND"} --seeds "${MODEL_SEEDS:-$HERE/seeds/model}" ${SHA:+--commit "$SHA"} \
    --ops "${MODEL_OPS:-2000}" --procs "${MODEL_PROCS:-3}" ${MODEL_ALSO:+--also "$MODEL_ALSO"} "$@" "$d"
}
volumes() {
  w=mac-control; all hfs "$W/control"
  for fs in "$@"; do
    w=mac-$path-$fs
    put "$IN/$fs.img" || { echo "not ok - $w: a volume from $IN"; continue; }
    if up; then
      if [ "${MODEL_GUEST_PUSH:-0}" = 1 ] && [ "$path" = cli ] && [ "$fs" = ext4 ]; then
        /usr/bin/python2.7 -B "$HERE/lib/model-errno-darwin.py" "$W/control" "$mp" \
          "$HERE/regressions/model/errno-parity.ops" "$OUT/errno-ext4.json" ||
          echo 'not ok - mac-cli-ext4: errno parity helper exited with a failure'
      fi
      all "$fs" "$mp" --remount "/bin/sh '$HERE/model-darwin.sh' --path $path remount"
      ! want full || model full "$fs" --procs "${MODEL_PROCS:-3}" --remount "/bin/sh '$HERE/model-darwin.sh' --path $path remount" "$mp"
      if down; then echo "ok - $w: it unmounts"; else echo "not ok - $w: it unmounts"; break; fi
    else
      echo "not ok - $w: it mounts"
    fi
    detach || { echo "not ok - $w: the image detaches"; break; }
    if [ "${MODEL_GUEST_PUSH:-0}" = 1 ] && [ "$w" = mac-cli-ext4 ]; then
      if [ -d "$MODEL_KEEP/manifests/$w" ] &&
         [ "$(find "$MODEL_KEEP/manifests/$w" -name '*.json' | wc -l)" -gt 0 ] &&
         gzip -c "$W/img" > "$MODEL_KEEP/$w.img.gz" &&
         /usr/bin/python2.7 -B "$HERE/lib/model-bundle.py" write "$MODEL_KEEP" "$fs" "$w"; then
        echo "ok - $w: detached image and exact checked manifests kept for Linux readback"
      else
        echo "not ok - $w: detached image and exact checked manifests kept for Linux readback"
      fi
    else
      [ -z "${MODEL_KEEP:-}" ] || cp "$W/img" "$MODEL_KEEP/$w.img"
    fi
    rm -f "$W/img"
  done
}
if [ -n "$less" ]; then
  me="/bin/sh '$HERE/model-darwin.sh'"
  /usr/bin/python2.7 -B "$HERE/lib/fsmodel.py" minimize --fs "$less" --where "mac-$path-$less" --limit "${MODEL_LIMIT:-20}" --remount "$me remount" \
    --renew "$me renew '$IN/$less.img'" --seconds "${MODEL_SECONDS:-600}" "$W/$MNT" "$from" "$to"
  bad=$?; /bin/sh "$HERE/model-darwin.sh" renew "$IN/$less.img" > /dev/null 2>&1; if down; then rm -rf "${W:?}"; fi; exit $bad
fi
if [ "$path" = login ]; then . "$HERE/lib/no-login.sh"; no_login || exit 1; fi
{ volumes "$@"; echo "# end"; } 2>&1 | awk '/^# end$/ { end = 1; next } /^1\.\./ { next }
  /^(not )?ok/ { t = $0; sub(/^(not )?ok [0-9]* *- /, "", t); bad += /^not/; print (/^not/ ? "not " : "") "ok " ++n " - " t; fflush(); next }
  { print; fflush() } END { if (!end) print "not ok " ++n " - every check ran"; print "1.." n; exit (bad || !end) }'
bad=$?
[ "$path" != login ] || restore_login
if down && detach; then rm -rf "${W:?}"; else echo "# still mounted or attached, so $W stays"; bad=1; fi
exit $bad
