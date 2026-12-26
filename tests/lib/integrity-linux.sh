#!/bin/sh
# platform: host-agnostic -- runs on Linux, and elsewhere exits 77
#   usage: integrity-linux.sh kernel|LKLFUSE DIR NAME...
#          Reads what tests/data-integrity.sh wrote on the Mac with no macFUSE in between, so a fault its write and read paths share
#          cannot cancel out. For each NAME (FS-PATH: ext4-cli, apfs-da), DIR/NAME.img.gz is mounted read-only and every file in
#          DIR/NAME.json's manifest is compared (tests/lib/integrity.py check).
#            kernel    this machine's own drivers, as root: ext4 btrfs xfs f2fs ntfs (ntfs3) exfat vfat
#            LKLFUSE   the Linux lklfuse at that path (build/build-lkl-linux.sh), which knows APFS too: in the build container with
#                      LINUX_HOST_FUSE=1. It has linuxfs's own drivers, but Linux's FUSE
#          A NAME that is missing, cannot be mounted or differs is not ok: nothing is skipped. Exit 1 if any is.
set -u
[ "$(uname -s)" = Linux ] || { echo "integrity-linux.sh: needs Linux" >&2; exit 77; }
[ $# -ge 3 ] || { echo "usage: integrity-linux.sh kernel|LKLFUSE DIR NAME..." >&2; exit 2; }
how=$1; D=$(cd "$2" && pwd) || exit 1; shift 2
HERE=$(cd "$(dirname "$0")" && pwd)
W=$(mktemp -d "${TMPDIR:-/tmp}/integrity-linux.XXXXXX") || exit 1
# platform: fusermount3 under Ubuntu's AppArmor cannot enter a mount point only its owner may (tests/gate0b-linux.sh), nor one under the build
#           container's TMPDIR, /work/tmp (CI run 52013149900: "fusermount3: mount failed: Permission denied"): the mount point is in /tmp
MNT=$(mktemp -d /tmp/integrity-linux-mnt.XXXXXX) || exit 1
chmod 755 "$MNT"
n=0 bad=0 pid=
notok() { n=$((n + 1)); echo "not ok $n - $1"; bad=1; }
up() {  # TYPE
  if [ "$how" = kernel ]; then modprobe "$1" 2> /dev/null; mount -t "$1" -o ro,loop "$W/img" "$MNT"; return; fi
  "$how" -f -o "type=$1,ro" "$W/img" "$MNT" > "$W/log" 2>&1 & pid=$!
  i=0
  until grep -q " $MNT " /proc/mounts; do
    i=$((i + 1)); [ $i -le 300 ] && kill -0 "$pid" 2> /dev/null || { tail -n 20 "$W/log"; return 1; }
    sleep 0.1
  done
  ls "$MNT" > /dev/null
}
down() {
  grep -q " $MNT " /proc/mounts || return 0
  if [ "$how" = kernel ]; then umount "$MNT"; else fusermount3 -u "$MNT" && wait "$pid"; fi
}
trap 'down' EXIT
for name in "$@"; do
  fs=${name%%-*}; case $fs in ntfs) type=ntfs3 ;; *) type=$fs ;; esac
  [ -f "$D/$name.img.gz" ] && [ -f "$D/$name.json" ] || { notok "$name: the Mac returned no such image and manifest"; continue; }
  rm -rf "${W:?}/state"; mkdir "$W/state"; cp "$D/$name.json" "$W/state/manifest.json"
  gzip -dc "$D/$name.img.gz" > "$W/img" || { notok "$name: its image unpacks"; continue; }
  if ! up "$type" > "$W/out" 2>&1; then sed 's/^/#   /' "$W/out"; notok "$name: Linux mounts it ($how, $type)"; down; continue; fi
  python3 -I -B "$HERE/integrity.py" check "$MNT/integrity" "$W/state" "$fs" "$name, read by Linux" --no-mac > "$W/out" 2>&1; rc=$?
  sed 's/^\([^#]\)/#   \1/' "$W/out"
  if [ $rc -eq 0 ]; then n=$((n + 1)); echo "ok $n - $name: Linux ($how) reads what the Mac wrote"; else notok "$name: Linux ($how) reads what the Mac wrote"; fi
  down || { notok "$name: it unmounts"; break; }
done
grep -q " $MNT " /proc/mounts || { rm -rf "${W:?}"; rmdir "$MNT"; }
echo "1..$n"
exit $bad
