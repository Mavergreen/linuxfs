#!/bin/sh
# platform: host-agnostic -- native negative controls for the E7 git comparison
set -u
HERE=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$HERE/lib/e7-git.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/e7-git-test.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT INT TERM
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
e7_git_fixture "$T" || exit 1
e7_git_workload "$T/source" "$T/control" || exit 1
e7_git_workload "$T/source" "$T/target" || exit 1
control=$(e7_git_result "$T/control") || exit 1
target=$(e7_git_result "$T/target") || exit 1
test "$control" = "$target" || exit 1
echo 'ok 1 - native control and target have the same committed and working bytes'
printf 'corruption\n' >> "$T/target/nested/report.txt" || exit 1
if e7_git_result "$T/target" >/dev/null 2>&1; then
  echo 'not ok 2 - changed working bytes must fail'; exit 1
fi
echo 'ok 2 - changed working bytes fail'
printf 'untracked\n' > "$T/control/untracked.txt" || exit 1
if e7_git_result "$T/control" >/dev/null 2>&1; then
  echo 'not ok 3 - unexpected name must fail'; exit 1
fi
echo 'ok 3 - unexpected name fails'
(cd "$T/target" && git checkout -- nested/report.txt) || exit 1
REAL_GIT=$(command -v git) || exit 1
mkdir "$T/bin" || exit 1
cat > "$T/bin/git" <<'SH'
#!/bin/sh
if [ "$1" = status ]; then exit 2; fi
exec "$E7_REAL_GIT" "$@"
SH
chmod +x "$T/bin/git" || exit 1
if E7_REAL_GIT=$REAL_GIT PATH="$T/bin:$PATH" e7_git_result "$T/target" >/dev/null 2>&1; then
  echo 'not ok 4 - a failed git status must fail'; exit 1
fi
echo 'ok 4 - a failed git status fails'
LINUXFS_DISPOSABLE_GUEST=0 sh "$HERE/e7-git-darwin.sh" "$T" "$T" >/dev/null 2>&1
if [ "$?" != 77 ]; then echo 'not ok 5 - guest guard must refuse native host'; exit 1; fi
echo 'ok 5 - guest guard refuses native host'
if e7_git_guard_version 10.9.5 && ! e7_git_guard_version 11.0 &&
   ! e7_git_guard_version '10.9.5
11.0'; then
  echo 'ok 6 - only 10.9 is admitted'
else echo 'not ok 6 - only 10.9 is admitted'; exit 1; fi
mounts='/dev/disk0s2 on / (hfs, local, journaled)
/dev/disk9s1 on /Volumes/e7 (macfuse_ext4, local)'
wrong='/dev/disk0s2 on / (hfs, local, journaled)
/dev/disk9s1 on /Volumes/e7 (macfuse_other, local)'
fakehfs='/dev/disk0s2 on /fake on / (hfs, local, journaled)
/dev/disk9s1 on /Volumes/e7 (macfuse_ext4, local)'
if e7_git_guard_mounts "$mounts" /Volumes/e7 ext4 /dev/disk9s1 &&
   ! e7_git_guard_mounts "$wrong" /Volumes/e7 ext4 /dev/disk9s1 &&
   ! e7_git_guard_mounts "$fakehfs" /Volumes/e7 ext4 /dev/disk9s1 &&
   ! e7_git_guard_mounts "$mounts" /Volumes/e7 ntfs /dev/disk9s1 &&
   ! e7_git_guard_mounts "$mounts" /Volumes/e7 ext4 /dev/disk10s1 &&
   ! e7_git_guard_mounts "$mounts" /Volumes/e7 exfat /dev/disk9s1; then
  echo 'ok 7 - HFS+, exact product type and image device are required'
else echo 'not ok 7 - HFS+, exact product type and image device are required'; exit 1; fi
printf 'wrong but committed\n' > "$T/target/nested/report.txt" || exit 1
(cd "$T/target" && git add nested/report.txt &&
  GIT_AUTHOR_DATE='2001-01-03T00:00:00 +0000' GIT_COMMITTER_DATE='2001-01-03T00:00:00 +0000' \
  git -c user.name='E7 fixture' -c user.email='e7@example.invalid' commit -qm wrong) || exit 1
if e7_git_result "$T/target" >/dev/null 2>&1; then
  echo 'not ok 8 - a clean commit of wrong bytes must fail'; exit 1
fi
echo 'ok 8 - a clean commit of wrong bytes fails'
cat > "$T/bin/stat" <<'SH'
#!/bin/sh
case "$E7_STAT_MODE:$3" in
  good:/hfs) echo 111 ;;
  good:/target) echo 222 ;;
  good:/) echo 111 ;;
  empty:/hfs) : ;;
  empty:/target) echo 222 ;;
  empty:/) echo 111 ;;
  failed:/hfs) echo 111; exit 2 ;;
  failed:/target) echo 222 ;;
  failed:/) echo 111 ;;
  colon:/hfs) echo '1:2' ;;
  colon:/target) echo 3 ;;
  colon:/) echo 111 ;;
  nested:/hfs) echo 333 ;;
  nested:/target) echo 222 ;;
  nested:/) echo 111 ;;
esac
SH
chmod +x "$T/bin/stat" || exit 1
if E7_STAT_MODE=good PATH="$T/bin:$PATH" e7_git_guard_device /hfs /target &&
   ! E7_STAT_MODE=empty PATH="$T/bin:$PATH" e7_git_guard_device /hfs /target &&
   ! E7_STAT_MODE=failed PATH="$T/bin:$PATH" e7_git_guard_device /hfs /target &&
   ! E7_STAT_MODE=colon PATH="$T/bin:$PATH" e7_git_guard_device /hfs /target &&
   ! E7_STAT_MODE=nested PATH="$T/bin:$PATH" e7_git_guard_device /hfs /target; then
  echo 'ok 9 - control must be on HFS+ root, distinct from target, with valid stat results'
else echo 'not ok 9 - control must be on HFS+ root, distinct from target, with valid stat results'; exit 1; fi
cat > "$T/bin/sw_vers" <<'SH'
#!/bin/sh
echo 10.9.5
test "$E7_VERSION_MODE" = good
SH
chmod +x "$T/bin/sw_vers" || exit 1
if E7_VERSION_MODE=good PATH="$T/bin:$PATH" e7_git_guard_platform &&
   ! E7_VERSION_MODE=failed PATH="$T/bin:$PATH" e7_git_guard_platform; then
  echo 'ok 10 - a printed version with failed sw_vers is refused'
else echo 'not ok 10 - a printed version with failed sw_vers is refused'; exit 1; fi
cat > "$T/bin/uname" <<'SH'
#!/bin/sh
echo Darwin
test "$E7_UNAME_MODE" = good
SH
cat > "$T/bin/id" <<'SH'
#!/bin/sh
case "$E7_ID_MODE" in
  good) echo 501 ;;
  failed) echo 501; exit 2 ;;
  empty) : ;;
  root) echo 0 ;;
esac
SH
chmod +x "$T/bin/uname" "$T/bin/id" || exit 1
if E7_UNAME_MODE=good E7_ID_MODE=good PATH="$T/bin:$PATH" e7_git_guard_identity &&
   ! E7_UNAME_MODE=failed E7_ID_MODE=good PATH="$T/bin:$PATH" e7_git_guard_identity &&
   ! E7_UNAME_MODE=good E7_ID_MODE=failed PATH="$T/bin:$PATH" e7_git_guard_identity &&
   ! E7_UNAME_MODE=good E7_ID_MODE=empty PATH="$T/bin:$PATH" e7_git_guard_identity &&
   ! E7_UNAME_MODE=good E7_ID_MODE=root PATH="$T/bin:$PATH" e7_git_guard_identity; then
  echo 'ok 11 - failed uname and failed, empty or root id are refused'
else echo 'not ok 11 - failed uname and failed, empty or root id are refused'; exit 1; fi
echo '1..11'
