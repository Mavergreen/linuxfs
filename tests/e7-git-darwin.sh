#!/bin/sh
# platform: macOS-only -- real git work on HFS+ and a mounted linuxfs volume, in a disposable 10.9 guest
# usage: e7-git-darwin.sh HFS-CONTROL-DIR LINUXFS-MOUNTPOINT FS /dev/diskNsM
# Keeps both trees for detached-image Linux readback; the caller must unmount and check them.
set -u
if [ "${LINUXFS_DISPOSABLE_GUEST:-0}" != 1 ]; then
  echo 'e7-git-darwin.sh: disposable Mac guest required -- skipping'
  exit 77
fi
[ $# -eq 4 ] || { echo 'usage: e7-git-darwin.sh HFS-CONTROL-DIR LINUXFS-MOUNTPOINT FS /dev/diskNsM' >&2; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$HERE/lib/e7-git.sh"
e7_git_guard_identity || { echo 'e7-git-darwin.sh: nonroot Darwin guest user required' >&2; exit 1; }
e7_git_guard_platform || { echo 'Mac OS X 10.9 required' >&2; exit 1; }
HFS=$(cd "$1" && pwd -P) || exit 1
TARGET=$(cd "$2" && pwd -P) || exit 1
case "$HFS" in /private/tmp|/private/tmp/*) ;; *) echo 'HFS control must be under /private/tmp' >&2; exit 1 ;; esac
mounts=$(mount) || exit 1
e7_git_guard_mounts "$mounts" "$TARGET" "$3" "$4" || {
  echo 'HFS+ control or exact linuxfs mount type/device is absent' >&2; exit 1;
}
e7_git_guard_device "$HFS" "$TARGET" || {
  echo 'control and target are on the same device' >&2; exit 1;
}
command -v git >/dev/null || { echo 'git is required' >&2; exit 1; }
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
W=$(mktemp -d "$HFS/e7-git.XXXXXX") || exit 1
echo "# HFS evidence: $W"
R=$(mktemp -d "$TARGET/e7-git.XXXXXX") || exit 1
echo "# linuxfs evidence: $R"
bad=0
e7_git_fixture "$W" || bad=1
[ "$bad" != 0 ] || e7_git_workload "$W/source" "$W/control" || bad=1
[ "$bad" != 0 ] || e7_git_workload "$W/source" "$R/target" || bad=1
if [ "$bad" = 0 ]; then
  e7_git_result "$W/control" > "$W/control.result" || bad=1
  e7_git_result "$R/target" > "$W/target.result" || bad=1
fi
if [ "$bad" = 0 ] && cmp -s "$W/control.result" "$W/target.result"; then
  echo 'ok 1 - git clone, update, gc and fsck match the HFS+ control'
else
  echo 'not ok 1 - git clone, update, gc and fsck match the HFS+ control'
  bad=1
fi
echo '1..1'
exit "$bad"
