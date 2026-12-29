#!/bin/sh
# platform: macOS-only -- hand-run E7 Git scenario on six product device mounts in a disposable 10.9 guest
# spec: tests/e7-git-guest.md -- detached image/result bundle and the still-open Linux readback
# usage: e7-git-guest.sh LINUX-MADE-FS-TEST OUT
# OUT keeps detached post-write images and results for a later independent Linux readback.
set -u
[ "${LINUXFS_DISPOSABLE_GUEST:-0}" = 1 ] || { echo 'e7-git-guest.sh: disposable guest required -- skipping'; exit 77; }
[ $# -eq 2 ] || { echo 'usage: e7-git-guest.sh LINUX-MADE-FS-TEST OUT' >&2; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$HERE/lib/e7-git.sh"
e7_git_guard_identity && e7_git_guard_platform || { echo 'e7-git-guest.sh: nonroot Darwin 10.9 required' >&2; exit 1; }
IN=$(cd "$1" && pwd -P) || exit 1
mkdir "$2" || { echo 'e7-git-guest.sh: OUT must be a new directory' >&2; exit 1; }
OUT=$(cd "$2" && pwd -P) || exit 1
LINUXFS_PREFIX=${LINUXFS_PREFIX:-/usr/local/mavergreen/linuxfs}; export LINUXFS_PREFIX
L=$LINUXFS_PREFIX/bin/linuxfs
[ -x "$L" ] || { echo "e7-git-guest.sh: missing $L" >&2; exit 1; }
command -v git >/dev/null 2>&1 && git --version > "$OUT/git-version.txt" 2>&1 || {
  echo 'e7-git-guest.sh: Git is absent or cannot run in this guest' >&2; exit 1;
}
sw_vers > "$OUT/guest-version.txt" 2>&1 || exit 1
retry=${E7_GUEST_RETRIES:-20}
case $retry in ''|*[!0-9]*) echo 'e7-git-guest.sh: invalid retry count' >&2; exit 2 ;; esac
[ "$retry" -le 20 ] || { echo 'e7-git-guest.sh: retry count above 20' >&2; exit 2; }
W=$(mktemp -d /private/tmp/e7-git-guest.XXXXXX) || exit 1
mkdir "$W/hfs" || { echo "# E7 scratch retained at $W"; exit 1; }
LINUXFS_DOMAIN=dev.mavergreen.linuxfs.e7-git-test.$$
LINUXFS_MACHINE_DOMAIN=$W/no-machine-domain LINUXFS_STATE=$W/state
LINUXFS_LOGS=$W/logs LINUXFS_LOCKS=$W/locks
export LINUXFS_DOMAIN LINUXFS_MACHINE_DOMAIN LINUXFS_STATE LINUXFS_LOGS LINUXFS_LOCKS
dev= mp= fsdir=$OUT img= attachment_verified=0 startup_safe=0

source_mounted() {
  now=$(mount) || return 2
  printf '%s\n' "$now" | awk -v d="$1" 'index($0, d " on ") == 1 { found = 1 } END { exit !found }'
}
image_info() {
  hdiutil info > "$W/hdiutil-info.$1" 2>&1 || return 1
  # platform: local 10.9.5 hdiutil info prints both headers even with zero images.
  grep -Eq '^framework[[:space:]]*:' "$W/hdiutil-info.$1" &&
    grep -Eq '^driver[[:space:]]*:' "$W/hdiutil-info.$1"
}
image_disk() {
  awk -v p="$img" '
    /^image-path/ { sub(/^image-path[ \t]*:[ \t]*/, ""); current = ($0 == p) }
    current && /^\/dev\/disk[0-9]+[ \t]/ && !seen[$1]++ { n++; disk = $1 }
    END { if (n == 1) print disk; else exit 1 }
  ' "$W/hdiutil-info.$1"
}
image_present() {
  awk -v p="$img" '/^image-path/ { sub(/^image-path[ \t]*:[ \t]*/, ""); if ($0 == p) found = 1 }
    END { exit !found }' "$W/hdiutil-info.$1"
}
down() {
  [ -n "$dev" ] || return 0
  [ "$startup_safe" -eq 1 ] || { echo 'e7-git-guest.sh: startup disk exclusion unverified; no unmount or detach attempted' >&2; return 1; }
  i=0
  while :; do
    image_info before-unmount || { echo 'e7-git-guest.sh: hdiutil info unavailable; no unmount attempted' >&2; return 1; }
    bound=$(image_disk before-unmount) || { echo 'e7-git-guest.sh: image/device binding unavailable; no unmount attempted' >&2; return 1; }
    [ "$bound" = "$dev" ] || { echo 'e7-git-guest.sh: image/device binding changed; no unmount attempted' >&2; return 1; }
    source_mounted "$dev"; r=$?
    case $r in 1) break ;; 0) ;; *) echo 'e7-git-guest.sh: cannot inspect mounts before detach' >&2; return 1 ;; esac
    diskutil unmount "$dev" >> "$fsdir/unmount.log" 2>&1 || :
    i=$((i + 1))
    [ "$i" -le "$retry" ] || { echo "e7-git-guest.sh: cannot unmount $dev" >&2; return 1; }
    sleep 1
  done
  mp=
  image_info before-detach || { echo 'e7-git-guest.sh: hdiutil info unavailable; no detach attempted' >&2; return 1; }
  bound=$(image_disk before-detach) || { echo 'e7-git-guest.sh: image/device binding unavailable; no detach attempted' >&2; return 1; }
  [ "$bound" = "$dev" ] || { echo 'e7-git-guest.sh: image/device binding changed; no detach attempted' >&2; return 1; }
  i=0
  until hdiutil detach "$dev" >> "$fsdir/detach.log" 2>&1; do
    i=$((i + 1))
    [ "$i" -le "$retry" ] || { echo "e7-git-guest.sh: cannot detach $dev" >&2; return 1; }
    sleep 1
  done
  detached=$dev
  dev=
  source_mounted "$detached"; r=$?
  [ "$r" -eq 1 ] || { echo "e7-git-guest.sh: $detached still mounted or mount table unavailable after detach" >&2; return 1; }
  image_info after-detach || { echo 'e7-git-guest.sh: hdiutil info failed after detach' >&2; return 1; }
  ! image_present after-detach || { echo 'e7-git-guest.sh: hdiutil still lists image after detach' >&2; return 1; }
  if [ "$attachment_verified" -ne 1 ]; then
    echo 'e7-git-guest.sh: detach attempted but attachment identity was unverified; inspect retained raw image and hdiutil state' >&2
    return 1
  fi
  attachment_verified=0
  startup_safe=0
}
finish() {
  status=$?
  trap - EXIT INT TERM HUP
  down || status=1
  if [ "$status" -eq 0 ] && [ -f "$OUT/complete" ]; then
    rm -rf "${W:?}" || status=1
  else
    echo "# E7 raw images and logs retained at $W"
  fi
  exit "$status"
}
trap finish EXIT
trap 'exit 130' INT TERM HUP

mount_point() {
  printf '%s\n' "$1" | awk -v d="$dev" -v type="macfuse_$2" '
    index($0, d " on ") == 1 {
      rest = substr($0, length(d) + 5)
      for (i = length(rest); i > 0; i--) if (substr(rest, i, 2) == " (") break
      if (i < 1 || index(substr(rest, i + 2), type ",") != 1) bad = 1
      else { n++; point = substr(rest, 1, i - 1) }
    }
    END { if (bad || n != 1) exit 1; print point }
  '
}
source_image() {
  if [ -L "$IN/$1.img" ] || [ -L "$IN/$1.img.gz" ]; then return 1; fi
  if [ -f "$IN/$1.img" ] && [ ! -e "$IN/$1.img.gz" ]; then
    cp "$IN/$1.img" "$img"
  elif [ -f "$IN/$1.img.gz" ] && [ ! -e "$IN/$1.img" ]; then
    gzip -dc "$IN/$1.img.gz" > "$img"
  else return 1; fi
}
sha() { shasum -a 256 "$1" | awk '{ print $1 }'; }
archive_image() {
  [ -z "$dev" ] || return 1
  post=$(sha "$img") || return 1
  printf '%s\n' "$post" | grep -Eq '^[0-9a-f]{64}$' || return 1
  printf '%s\n' "$post" > "$fsdir/post-image.sha256" || return 1
  gzip -1c "$img" > "$fsdir/image.img.gz" && gzip -t "$fsdir/image.img.gz" || return 1
  unpacked=$(gzip -dc "$fsdir/image.img.gz" | shasum -a 256 | awk '{ print $1 }') || return 1
  [ "$unpacked" = "$post" ] || { echo "e7-git-guest.sh: $fs compressed image differs from detached raw image" >&2; return 1; }
  packed=$(sha "$fsdir/image.img.gz") || return 1
  printf '%s\n' "$packed" | grep -Eq '^[0-9a-f]{64}$' || return 1
  printf '%s\n' "$packed" > "$fsdir/image.img.gz.sha256"
}
scenario_results() {
  [ "$(grep -c '^# HFS evidence: ' "$fsdir/scenario.log")" -eq 1 ] &&
  [ "$(grep -c '^# linuxfs evidence: ' "$fsdir/scenario.log")" -eq 1 ] &&
  [ "$(grep -c '^ok 1 - git clone, update, gc and fsck match the HFS+ control$' "$fsdir/scenario.log")" -eq 1 ] &&
  [ "$(grep -c '^1\.\.1$' "$fsdir/scenario.log")" -eq 1 ] &&
  [ "$(grep -Ec '^ok [0-9]+ - ' "$fsdir/scenario.log")" -eq 1 ] &&
  [ "$(grep -Ec '^1\.\.' "$fsdir/scenario.log")" -eq 1 ] &&
  ! grep -Fq 'not ok' "$fsdir/scenario.log" || return 1
  h=$(sed -n 's/^# HFS evidence: //p' "$fsdir/scenario.log")
  t=$(sed -n 's/^# linuxfs evidence: //p' "$fsdir/scenario.log")
  case $h in "$W/hfs"/e7-git.*) ;; *) return 1 ;; esac
  case $t in "$mp"/e7-git.*) ;; *) return 1 ;; esac
  [ "$(cd "$h" && pwd -P)" = "$h" ] && [ "$(cd "$t" && pwd -P)" = "$t" ] || return 1
  [ -s "$h/control.result" ] && [ -s "$h/target.result" ] &&
    cmp -s "$h/control.result" "$h/target.result" || return 1
  cp "$h/control.result" "$fsdir/control.result" &&
    cp "$h/target.result" "$fsdir/target.result" || return 1
  printf '/%s/target\n' "${t##*/}" > "$fsdir/target.path"
}
run_one() {
  fs=$1 fsdir=$OUT/$1 img=$W/$1.img attachment_verified=0 startup_safe=0
  mkdir "$fsdir" || return 1
  source_image "$fs" || { echo "e7-git-guest.sh: missing or ambiguous $fs image" >&2; return 1; }
  before=$(sha "$img") || return 1
  printf '%s\n' "$before" | grep -Eq '^[0-9a-f]{64}$' || return 1
  printf '%s\n' "$before" > "$fsdir/source-image.sha256" || return 1
  attach_rc=0
  hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage "$img" > "$fsdir/attach.log" 2>&1 || attach_rc=$?
  from_attach=$(awk '$1 ~ /^\/dev\/disk[0-9]+$/ { n++; d = $1 } END { if (n == 1) print d; else exit 1 }' "$fsdir/attach.log") || from_attach=
  from_info=
  if image_info after-attach; then from_info=$(image_disk after-attach) || from_info=; fi
  dev=$from_info
  if [ -z "$dev" ]; then
    echo 'e7-git-guest.sh: exact image/device binding unknown; no detach attempted; inspect retained raw image and hdiutil state before reuse' >&2
    return 1
  fi
  root_mounts=$(mount) || return 1
  root_source=$(printf '%s\n' "$root_mounts" | awk '$2 == "on" && $3 == "/" && $4 ~ /^\(hfs,/ {
    n++; d = $1 } END { if (n == 1 && d ~ /^\/dev\/disk[0-9]+s[0-9]+$/) print d; else exit 1 }') || return 1
  root_whole=$(printf '%s\n' "$root_source" | sed 's/s[0-9][0-9]*$//')
  if [ -z "$root_whole" ] || [ "$dev" = /dev/disk0 ] || [ "$dev" = "$root_whole" ]; then
    echo 'e7-git-guest.sh: refusing guest startup disk; attached state needs inspection' >&2
    dev=
    return 1
  fi
  startup_safe=1
  if [ "$attach_rc" -ne 0 ] || [ -z "$from_info" ] ||
     { [ -n "$from_attach" ] && [ "$from_attach" != "$from_info" ]; }; then
    echo 'e7-git-guest.sh: attach status or image/device identity is unverified; detaching known non-startup device' >&2
    return 1
  fi
  attachment_verified=1
  good=1
  if "$L" mount "$dev" > "$fsdir/mount-command.log" 2>&1; then
    mounts=$(mount) || return 1
    printf '%s\n' "$mounts" > "$fsdir/mounts.txt"
    mp=$(mount_point "$mounts" "$fs") || good=0
    if [ "$good" -eq 1 ] && e7_git_guard_mounts "$mounts" "$mp" "$fs" "$dev" && [ -d "$mp" ]; then
      sh "$HERE/e7-git-darwin.sh" "$W/hfs" "$mp" "$fs" "$dev" > "$fsdir/scenario.log" 2>&1 || good=0
      [ "$good" -ne 1 ] || scenario_results || good=0
    else good=0; fi
  else good=0; fi
  down || return 1
  archive_image || { echo "e7-git-guest.sh: detached $fs image archive failed" >&2; return 1; }
  [ "$good" -eq 1 ]
}
n=0
for fs in ext4 ntfs btrfs xfs f2fs apfs; do
  n=$((n + 1))
  if run_one "$fs"; then echo "ok $n - $fs Git work, exact product mount, detached image and results"
  else echo "not ok $n - $fs Git work, mount or detached evidence"; echo '1..6'; exit 1; fi
done
echo '1..6'
printf '%s\n' 'guest scenario passed; independent Linux readback remains required' > "$OUT/complete"
exit 0
