#!/bin/sh
# platform: host-agnostic -- runs on Linux, and elsewhere exits 77
# spec: tests/e7-git-guest.md -- independent Linux readback of detached E7 guest images and Git repositories
# usage: e7-git-readback-linux.sh kernel|LKLFUSE OUT FS...
set -u
[ "$(uname -s)" = Linux ] || { echo 'e7-git-readback-linux.sh: needs Linux' >&2; exit 77; }
[ $# -ge 3 ] && [ -d "$2" ] || { echo 'usage: e7-git-readback-linux.sh kernel|LKLFUSE OUT FS...' >&2; exit 2; }
how=$1
D=$(cd "$2" && pwd -P) || exit 1
shift 2
if [ "$how" = kernel ]; then
  [ "$(id -u)" = 0 ] || { echo 'e7-git-readback-linux.sh: kernel mode requires root' >&2; exit 2; }
else
  [ -x "$how" ] || { echo "e7-git-readback-linux.sh: missing executable lklfuse at $how" >&2; exit 2; }
fi
command -v git >/dev/null 2>&1 || { echo 'e7-git-readback-linux.sh: git is required' >&2; exit 2; }
command -v sha256sum >/dev/null 2>&1 || { echo 'e7-git-readback-linux.sh: sha256sum is required' >&2; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$HERE/e7-git.sh"
W=$(mktemp -d "${TMPDIR:-/tmp}/e7-readback.XXXXXX") || exit 1
# platform: fusermount3 under Ubuntu AppArmor needs a mount point under /tmp with mode 755
MNT=$(mktemp -d /tmp/e7-readback-mnt.XXXXXX) || { rm -rf "$W"; exit 1; }
chmod 755 "$MNT" || { rm -rf "$W" "$MNT"; exit 1; }
n=0 bad=0 pid= mounted=0
ok() { n=$((n + 1)); echo "ok $n - $1"; }
notok() { n=$((n + 1)); echo "not ok $n - $1"; bad=1; }
down() {
  [ "$mounted" -eq 1 ] || grep -Fq " $MNT " /proc/mounts || return 0
  if [ "$how" = kernel ]; then
    umount "$MNT" || return 1
    mounted=0
  else
    fusermount3 -u "$MNT" || return 1
    mounted=0
    if [ -n "$pid" ]; then
      wait "$pid" || { pid=; return 1; }
      pid=
    fi
  fi
}
cleanup() {
  trap - EXIT INT TERM HUP
  if down; then rm -rf "${W:?}"; rmdir "$MNT" 2>/dev/null || :; else echo "# still mounted: kept $W and $MNT" >&2; fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
if [ ! -f "$D/complete" ]; then
  notok "guest bundle $D lacks complete marker"
  echo "1..$n"
  exit 1
fi
for fs in "$@"; do
  case $fs in
    ext4|ntfs|btrfs|xfs|f2fs|apfs) ;;
    *) notok "$fs: unknown filesystem"; continue ;;
  esac
  fsdir=$D/$fs
  if [ ! -f "$fsdir/image.img.gz" ] || [ ! -f "$fsdir/image.img.gz.sha256" ] ||
     [ ! -f "$fsdir/post-image.sha256" ] || [ ! -s "$fsdir/control.result" ] ||
     [ ! -s "$fsdir/target.result" ] || [ ! -s "$fsdir/target.path" ]; then
    notok "$fs: guest bundle is missing required image, checksum, result or target.path"
    continue
  fi
  if ! cmp -s "$fsdir/control.result" "$fsdir/target.result"; then
    notok "$fs: guest control.result and target.result differ"
    continue
  fi
  want_gz=$(tr -d '[:space:]' < "$fsdir/image.img.gz.sha256")
  got_gz=$(sha256sum "$fsdir/image.img.gz" | awk '{ print $1 }')
  if [ "$got_gz" != "$want_gz" ]; then
    notok "$fs: image.img.gz SHA-256 mismatch ($got_gz != $want_gz)"
    continue
  fi
  if ! gzip -dc "$fsdir/image.img.gz" > "$W/img"; then
    notok "$fs: image.img.gz decompression failed"
    continue
  fi
  want_raw=$(tr -d '[:space:]' < "$fsdir/post-image.sha256")
  got_raw=$(sha256sum "$W/img" | awk '{ print $1 }')
  if [ "$got_raw" != "$want_raw" ]; then
    notok "$fs: decompressed image SHA-256 mismatch ($got_raw != $want_raw)"
    continue
  fi
  if ! awk 'NR == 1 && /^\/e7-git\.[A-Za-z0-9._-]+\/target$/ && index($0, "..") == 0 { ok = 1 }
            END { exit !(NR == 1 && ok) }' "$fsdir/target.path"; then
    notok "$fs: invalid or unsafe target.path"
    continue
  fi
  rel=$(cat "$fsdir/target.path")
  case $fs in ntfs) type=ntfs3 ;; *) type=$fs ;; esac
  if [ "$how" = kernel ]; then
    if [ "$type" = apfs ]; then
      notok "$fs: APFS requires the Linux lklfuse fallback reader, not kernel mode"
      continue
    fi
    modprobe "$type" 2>/dev/null || :
    if ! grep -qw "$type" /proc/filesystems; then
      notok "$fs: native Linux kernel driver $type is unavailable"
      continue
    fi
    if ! mount -t "$type" -o ro,loop "$W/img" "$MNT" > "$W/mount.log" 2>&1; then
      sed 's/^/#   /' "$W/mount.log"
      notok "$fs: native Linux $type read-only mount failed"
      continue
    fi
    mounted=1
  else
    [ "$fs" != apfs ] || echo '# APFS readback uses Linux lklfuse, a weaker fallback than a native kernel reader'
    "$how" -f -o "type=$type,ro" "$W/img" "$MNT" > "$W/daemon.log" 2>&1 &
    pid=$!
    i=0
    while ! grep -Fq " $MNT " /proc/mounts; do
      i=$((i + 1))
      if [ "$i" -gt 300 ] || ! kill -0 "$pid" 2>/dev/null; then
        tail -n 20 "$W/daemon.log" | sed 's/^/#   /'
        notok "$fs: Linux lklfuse ($type) read-only mount failed"
        kill "$pid" 2>/dev/null || :
        wait "$pid" 2>/dev/null || :
        pid=
        break
      fi
      sleep 0.1
    done
    [ -n "$pid" ] || continue
    mounted=1
  fi
  repo=$MNT$rel
  mnt_real=$(cd "$MNT" && pwd -P) || {
    notok "$fs: cannot resolve mountpoint"
    down || break
    continue
  }
  if [ -L "${repo%/target}" ] || [ -L "$repo" ] || [ ! -d "$repo" ] ||
     [ "$(cd "$repo" && pwd -P)" != "$mnt_real$rel" ]; then
    notok "$fs: target repository $rel is absent, symlinked or escapes mountpoint"
    down || break
    continue
  fi
  if GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0 \
     GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0='*' \
     e7_git_result "$repo" > "$W/linux.result" 2> "$W/git.err" &&
     cmp -s "$fsdir/control.result" "$W/linux.result"; then
    ok "$fs: Linux ($how, $type) reads detached Git repo matching HFS+ control"
  else
    sed 's/^/#   /' "$W/git.err"
    diff -u "$fsdir/control.result" "$W/linux.result" 2>/dev/null | sed 's/^/#   /' || :
    notok "$fs: Linux ($how, $type) Git readback failed or differed from control.result"
  fi
  if ! down; then
    notok "$fs: read-only unmount failed"
    break
  fi
  after_raw=$(sha256sum "$W/img" | awk '{ print $1 }')
  if [ "$after_raw" = "$want_raw" ]; then
    ok "$fs: read-only Linux readback left detached image bytes unchanged"
  else
    notok "$fs: read-only Linux readback modified detached image bytes ($after_raw != $want_raw)"
  fi
done
echo "1..$n"
exit "$bad"
