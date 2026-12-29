#!/bin/sh
# platform: host-agnostic -- on the Linux host (build/linux-host.sh, LINUX_HOST_FUSE=1)
#   usage: model-linux.sh [FS...]
#          Several programs at once, against a model (tests/lib/fsmodel.py), on each FS through lklfuse and Linux's FUSE: every
#          operation in tests/regressions/model, then random ones from tests/seeds/model and one seed from the commit, then a volume
#          filled to the brim, worked on, emptied and reused; each with remounts; last the filesystem's own checker. FS may name a
#          variant: ext4-1k (blocks), vfat-12, vfat-16, exfat-32k (clusters), ntfs-4k (sectors). Default: all.
#          The control, first, is a folder of this machine's own disk (MODEL_CONTROL, default TMPDIR).
#          MODEL_ONLY is one of regressions, random, full. MODEL_SEEDS is another file of seeds, MODEL_OPS operations for each
#          (default 2000), MODEL_COMMIT the commit (default GITHUB_SHA, or HEAD), MODEL_JOBS filesystems at a time (default 2),
#          MODEL_OUT where a failing seed's operations go (default: a folder that is named). MODEL_ALSO, a command, runs after each seed with an
#          empty folder of the volume as its last argument, and must exit 0. Skips (77) off Linux or without /dev/fuse.
#          model-linux.sh minimize FS FILE.ops NEW.ops   the fewest of FILE.ops's operations that still fail so, on a new volume each time
#          MODEL_SIZE is a volume's size (default 256M), MODEL_IMAGES a folder whose FS.img.gz is the volume instead, MODEL_MB the memory of
#          lklfuse's kernel (default its own), MODEL_PROCS how many programs work at once (default 3), but in tests/regressions/model.
#          LKLFUSE is the program, default /work/gate0-linux/out/lklfuse, built when it is missing.
#          MODEL_EVIDENCE is an output directory off the mounted filesystem for checked model manifests and detached images.
#          MODEL_FAILURES is an output directory off the mounted filesystem for failed full-volume images and logs.
#          In the push job (LINUXFS_MODEL_PUSH=1), no FS arguments run the kept regressions on ext4; an explicit FS list
#          or a manual run keeps the full selection. This slice is not E2's completed acceptance.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LKLFUSE=${LKLFUSE:-/work/gate0-linux/out/lklfuse}
FUSE_UP_SECONDS=${FUSE_UP_SECONDS:-120}
. "$ROOT/tests/lib/fuse-answers.sh"
. "$ROOT/tests/lib/model-full-failure.sh"
up() { # NAME: mounts $W/NAME.img on its mount point
  type=${1%%-*} opts=; case $type in ntfs) type=ntfs3 ;; apfs) opts=,opts=readwrite ;; esac
  rm -f "$W/pid.$1" "$W/rc.$1"
  ( "$LKLFUSE" -f -o "type=$type${MODEL_MB:+,mb=$MODEL_MB}$opts" "$W/$1.img" "$(at "$1")" >> "$W/said.$1" 2>&1 < /dev/null & echo $! > "$W/pid.$1"; wait $!; echo $? > "$W/rc.$1" ) > /dev/null 2>&1 &
  until [ -s "$W/pid.$1" ]; do sleep 0.1; done; p=$(cat "$W/pid.$1")
  fuse_up "$(at "$1")" $p || { tail -20 "$W/said.$1"; return 1; }
}
down() { # NAME: unmounts it, and waits for its lklfuse to have written all
  p=$(cat "$W/pid.$1"); fusermount3 -u "$(at "$1")" || return 1
  i=0; while kill -0 "$p" 2>/dev/null; do i=$((i + 1)); [ $i -le 1200 ] || { echo "its lklfuse still runs after 2 minutes"; return 1; }; sleep 0.1; done
  i=0; until [ -s "$W/rc.$1" ] || [ $i -gt 50 ]; do i=$((i + 1)); sleep 0.1; done
  rm -f "$W/pid.$1"; [ "$(cat "$W/rc.$1")" = 0 ] || { echo "its lklfuse ended with status $(cat "$W/rc.$1"):"; tail -40 "$W/said.$1"; return 1; }
}
at() { printf '%s/%s Café 한글\n' "$M" "$1"; }
end() { # NAME: a volume that will not unmount is let go, its lklfuse killed
  if [ -f "$W/pid.$1" ]; then
    failed_pid=$(cat "$W/pid.$1")
    kill -9 "$failed_pid" 2>/dev/null || :
  else failed_pid=; fi
  fusermount3 -uz "$(at "$1")" 2>/dev/null || :
  if [ -n "$failed_pid" ]; then
    failed_wait=0
    while kill -0 "$failed_pid" 2>/dev/null; do
      failed_wait=$((failed_wait + 1))
      [ "$failed_wait" -le 1200 ] || return 1
      sleep 0.1
    done
  fi
  rm -f "$W/pid.$1"
}
new() { # NAME IMAGE
  if [ "${MODEL_IMAGES:-}" ]; then gzip -dc "$MODEL_IMAGES/$1.img.gz" > "$2"; return; fi
  size=${MODEL_SIZE:-256M}; case $1 in xfs) size=320M ;; vfat-12) size=100M ;; esac
  truncate -s "$size" "$2"
  case $1 in
    ext4) mkfs.ext4 -q -F "$2" ;;
    ext4-1k) mkfs.ext4 -q -F -b 1024 "$2" ;;
    ntfs) mkntfs -q -F -Q "$2" ;;
    ntfs-4k) mkntfs -q -F -Q -s 4096 "$2" ;;
    xfs|btrfs) "mkfs.$1" -q -f "$2" ;;
    f2fs) mkfs.f2fs -q "$2" ;;
    exfat) mkfs.exfat "$2" ;;
    exfat-32k) mkfs.exfat -c 32K "$2" ;;
    vfat) mkfs.vfat -F 32 "$2" ;;
    vfat-12) mkfs.vfat -F 12 -s 64 "$2" ;;
    vfat-16) mkfs.vfat -F 16 "$2" ;;
    apfs) mkapfs "$2" ;;
    *) echo "no such filesystem: $1"; false ;;
  esac
}
checked() { # NAME IMAGE: the filesystem's own checker, which changes nothing
  case ${1%%-*} in
    ext4) e2fsck -fn "$2" ;;
    btrfs) btrfs check --readonly "$2" ;;
    xfs) xfs_repair -n "$2" ;;
    f2fs) fsck.f2fs --dry-run "$2" ;;
    ntfs) ntfsfix -n "$2" ;;
    exfat) fsck.exfat -n "$2" ;;
    vfat) fsck.vfat -n "$2" ;;
    apfs) apfsck "$2" ;;
  esac
}
case ${1:-} in
  remount) W=$3 M=$4; down "$2" && up "$2"; exit ;;
  renew) W=$3 M=$4; end "$2"; rm -f "$W/$2.img"; new "$2" "$W/$2.img" > "$W/said.$2" 2>&1 && up "$2"; exit ;;
esac
[ "$(uname -s)" = Linux ] || { echo "model-linux.sh: Linux host only" >&2; exit 77; }
[ -c /dev/fuse ] || { echo "model-linux.sh: no /dev/fuse (LINUX_HOST_FUSE=1?)" >&2; exit 77; }
if [ $# -eq 0 ]; then
  if [ "${LINUXFS_MODEL_PUSH:-0}" = 1 ]; then
    set -- ext4
    MODEL_ONLY=${MODEL_ONLY:-regressions}
  elif [ -n "${MAVERICKS_TEST_JOBS:-}" ]; then
    echo 'not ok - model-linux.sh: CI did not select a bounded E2 push run' >&2
    exit 1
  else
    set -- ext4 btrfs xfs f2fs ntfs exfat vfat apfs ext4-1k vfat-12 vfat-16 exfat-32k ntfs-4k
  fi
fi
if [ "$1" != minimize ] && ! model_unique_fs_args "$@"; then
  echo 'model-linux.sh: duplicate or malformed filesystem arguments' >&2
  exit 2
fi
if [ ! -x "$LKLFUSE" ]; then
  log=${TMPDIR:-/tmp}/model-build.log
  sh "$ROOT/build/build-lkl-linux.sh" "$(dirname "$LKLFUSE")" > "$log" 2>&1 && [ -x "$LKLFUSE" ] ||
    { echo "model-linux.sh: building lklfuse failed:" >&2; tail -20 "$log" >&2; exit 1; }
fi
export LKLFUSE FUSE_UP_SECONDS
W=$(mktemp -d "${TMPDIR:-/tmp}/model.XXXXXX")
# platform: GitHub's runner's AppArmor keeps fusermount3 out of a mount point only its owner may search (lklfuse-gone-linux.sh)
M=$(mktemp -d /tmp/model-mnt.XXXXXX); chmod 755 "$M"
C=$(mktemp -d "${MODEL_CONTROL:-${TMPDIR:-/tmp}}/model-own.XXXXXX")
OUT=${MODEL_OUT:-$(mktemp -d "${TMPDIR:-/tmp}/model-out.XXXXXX")}; mkdir -p "$OUT"
FULL_FAILURES=${MODEL_FAILURES:-$OUT/full-failures}
SHA=${MODEL_COMMIT:-${GITHUB_SHA:-$(git -C "$ROOT" rev-parse HEAD 2>/dev/null)}}
stop() {
  for m in "$M"/*; do [ ! -d "$m" ] || fusermount3 -uz "$m" 2>/dev/null; done
  for p in "$W"/pid.*; do [ ! -f "$p" ] || kill -9 "$(cat "$p")" 2>/dev/null; done
  model_full_cleanup_work "$W"
  rm -rf "${C:?}"; rmdir "$M"/* "$M" "$OUT" 2>/dev/null
}
trap stop EXIT
# spec: tests/lib/fsmodel.py -- 1 is a check that failed, and has said so; 4 too, but the volume may be past use, and what follows gets a new one;
#       anything else that is not 0 is fsmodel.py itself failing
model() { # COMMAND FS WHERE [ARGUMENT...]
  c=$1 f=$2 w=$3; shift 3
  manifests=
  if [ -n "${MODEL_EVIDENCE:-}" ] && [ "$w" != control ]; then
    case $c in
      run|replay)
        manifests=$MODEL_EVIDENCE/manifests/$w
        mkdir -p "$manifests" || { echo "not ok - $w: manifest output directory"; return 1; }
        before=$(find "$manifests" -name '*.json' | wc -l)
        set -- --manifest "$manifests" "$@" ;;
    esac
  fi
  python3 -B "$ROOT/tests/lib/fsmodel.py" "$c" --fs "$f" --where "$w" --out "$OUT" --limit "${MODEL_LIMIT:-300}" "$@"
  rc=$?
  if [ "$rc" -eq 0 ] && [ -n "$manifests" ]; then
    after=$(find "$manifests" -name '*.json' | wc -l)
    [ "$after" -gt "$before" ] || echo "not ok - $w: $c produced no checked manifest"
  fi
  case $rc in
    0|1) ;;
    4) [ "$w" = control ] || [ "$c" = full ] || sh "$ROOT/tests/model-linux.sh" renew "${w#linux-}" "$W" "$M" || echo "not ok - $f, $w: a new volume" ;;
    *) echo "not ok - $f, $w: fsmodel.py $c ran" ;;
  esac
  return "$rc"
}
want() { case ${MODEL_ONLY:-$1} in "$1") ;; *) false ;; esac; }
retain_full_failure() { # NAME REASON: called only after the daemon has stopped
  if model_full_failure "$1" "$W/$1.img" "$W/said.$1" "$W/check.$1" "$OUT/linux-$1-full.log" "$FULL_FAILURES" "$2"; then
    echo "ok - $1: failed full-volume image and logs retained"
  else
    : > "$W/retain-failed"
    echo "not ok - $1: failed full-volume image and logs retained; original kept at $W"
  fi
}
all() { # FS WHERE FOLDER [ARGUMENT...]
  f=$1 w=$2 d=$3; shift 3
  if want regressions; then for r in "$ROOT"/tests/regressions/model/*.ops; do [ ! -f "$r" ] || model replay "$f" "$w" "$@" "$d" "$r"; done; fi
  ! want random || model run "$f" "$w" ${MODEL_AROUND:+--around "$MODEL_AROUND"} --seeds "${MODEL_SEEDS:-$ROOT/tests/seeds/model}" ${SHA:+--commit "$SHA"} --ops "${MODEL_OPS:-2000}" --procs "${MODEL_PROCS:-3}" \
    ${MODEL_ALSO:+--also "$MODEL_ALSO"} "$@" "$d"
}
one() { # NAME: its own volume, from nothing
  fs=$1
  if want full; then
    if ! mkdir -p "$FULL_FAILURES" || ! model_full_paths_fresh "$fs" "$OUT" "$FULL_FAILURES"; then
      echo "not ok - $fs: fresh full-volume failure and operation-log paths"
      return
    fi
    probe=$(mktemp "$FULL_FAILURES/.probe.XXXXXX") || { echo "not ok - $fs: writable full-volume failure directory"; return; }
    rm -f "$probe"
  fi
  if [ -n "${MODEL_EVIDENCE:-}" ] &&
     { [ -e "$MODEL_EVIDENCE/linux-$fs.img.gz" ] || [ -e "$MODEL_EVIDENCE/linux-$fs.bundle.json" ] || [ -e "$MODEL_EVIDENCE/manifests/linux-$fs" ]; }; then
    echo "not ok - $fs: model evidence output already exists; use a new directory"
    return
  fi
  new "$fs" "$W/$fs.img" > "$W/said.$fs" 2>&1 || { cat "$W/said.$fs"; echo "not ok - $fs: an image"; return; }
  : > "$W/said.$fs"; mkdir "$(at "$fs")"
  if ! up "$fs"; then
    echo "not ok - $fs: mounted"
    if end "$fs"; then
      if want full; then retain_full_failure "$fs" 'mount failed'; fi
    else
      : > "$W/retain-failed"
      echo "not ok - $fs: daemon stopped before evidence retention"
    fi
    return
  fi
  set -- --remount "sh '$ROOT/tests/model-linux.sh' remount '$fs' '$W' '$M'"
  all "${fs%%-*}" "linux-$fs" "$(at "$fs")" "$@"
  full_failed=0
  if want full; then model full "${fs%%-*}" "linux-$fs" --procs "${MODEL_PROCS:-3}" "$@" "$(at "$fs")" || full_failed=1; fi
  # platform: lklfuse prints LKL's console, so what the kernel said of the volume is there
  clean=1
  if grep -E 'BUG:|WARNING:|Kernel panic|corrupt|EXT4-fs error|BTRFS error|XFS .*(Internal|Metadata)' "$W/said.$fs"; then echo "not ok - $fs: the kernel had nothing to say against it"; clean=0; fi
  if down "$fs"; then echo "ok - $fs: it unmounts"; else
    echo "not ok - $fs: it unmounts"; clean=0
    if ! end "$fs"; then
      : > "$W/retain-failed"
      echo "not ok - $fs: daemon stopped before checker and evidence retention"
      return
    fi
  fi
  if checked "$fs" "$W/$fs.img" > "$W/check.$fs" 2>&1; then echo "ok - $fs: its checker finds nothing"; else tail -30 "$W/check.$fs"; echo "not ok - $fs: its checker finds nothing"; clean=0; fi
  if want full && { [ "$full_failed" -ne 0 ] || [ "$clean" -ne 1 ]; }; then
    retain_full_failure "$fs" "full=$full_failed clean=$clean"
  fi
  [ ! -f "$W/retain-failed" ] || return
  if [ -n "${MODEL_EVIDENCE:-}" ] && [ "$clean" -eq 1 ]; then
    if [ -d "$MODEL_EVIDENCE/manifests/linux-$fs" ] &&
       [ "$(find "$MODEL_EVIDENCE/manifests/linux-$fs" -name '*.json' | wc -l)" -gt 0 ] &&
       gzip -c "$W/$fs.img" > "$MODEL_EVIDENCE/linux-$fs.img.gz" &&
       python3 -I "$ROOT/tests/lib/model-bundle.py" write "$MODEL_EVIDENCE" "$fs"; then
      echo "ok - $fs: detached image and checked manifests kept for Linux readback"
    else
      rm -f "$MODEL_EVIDENCE/linux-$fs.img.gz" "$MODEL_EVIDENCE/linux-$fs.bundle.json"
      echo "not ok - $fs: detached image and checked manifests kept for Linux readback"
    fi
  fi
  rm -f "$W/$fs.img"
}
if [ "$1" = minimize ]; then
  mkdir "$(at "$2")"
  python3 -B "$ROOT/tests/lib/fsmodel.py" minimize --fs "${2%%-*}" --where "linux-$2" --limit "${MODEL_LIMIT:-60}" --remount "sh '$ROOT/tests/model-linux.sh' remount '$2' '$W' '$M'" \
    --renew "sh '$ROOT/tests/model-linux.sh' renew '$2' '$W' '$M'" "$(at "$2")" "$3" "$4"; exit
fi
{ all ext4 control "$C"; echo "# end"; } > "$W/out.0" 2>&1
i=0 out="$W/out.0" jobs=
for fs in "$@"; do
  { one "$fs"; echo "# end"; } > "$W/out.$fs" 2>&1 &
  out="$out $W/out.$fs" jobs="$jobs $!" i=$((i + 1))
  # shellcheck disable=SC2086 # $jobs is split into process IDs on purpose
  [ $((i % ${MODEL_JOBS:-2})) != 0 ] || { wait $jobs; jobs=; }
done
# shellcheck disable=SC2086
[ -z "$jobs" ] || wait $jobs
# shellcheck disable=SC2086 # $out is split into file names on purpose
cat $out | awk -v want=$((i + 1)) '/^# end$/ { end++; next } /^1\.\./ { next }
  /^(not )?ok/ { t = $0; sub(/^(not )?ok [0-9]* *- /, "", t); bad += /^not/; print (/^not/ ? "not " : "") "ok " ++n " - " t; next }
  { print } END { if (end != want) print "not ok " ++n " - every check ran"; print "1.." n; exit (bad || end != want) }'
