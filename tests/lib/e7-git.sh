#!/bin/sh
# platform: host-agnostic -- sourced by the E7 guest scenario and its native controls

e7_git_guard_version() {
  case "$1" in 10.9.*) e7_patch=${1#10.9.} ;; *) return 1 ;; esac
  case "$e7_patch" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac
}

e7_git_guard_identity() {
  e7_kernel=$(uname -s) || return 1
  test "$e7_kernel" = Darwin || return 1
  e7_uid=$(id -u) || return 1
  case "$e7_uid" in ''|*[!0-9]*) return 1 ;; esac
  test "$e7_uid" != 0
}

e7_git_guard_platform() {
  command -v sw_vers >/dev/null 2>&1 || return 1
  # platform: guarded macOS-only call -- command -v sw_vers checked above
  e7_version=$(sw_vers -productVersion) || return 1
  e7_git_guard_version "$e7_version"
}

e7_git_guard_device() {
  e7_hfs_dev=$(stat -f '%d' "$1") || return 1
  e7_target_dev=$(stat -f '%d' "$2") || return 1
  e7_root_dev=$(stat -f '%d' /) || return 1
  case "$e7_hfs_dev" in ''|*[!0-9]*) return 1 ;; esac
  case "$e7_target_dev" in ''|*[!0-9]*) return 1 ;; esac
  case "$e7_root_dev" in ''|*[!0-9]*) return 1 ;; esac
  test "$e7_hfs_dev" = "$e7_root_dev" && test "$e7_hfs_dev" != "$e7_target_dev"
}

e7_git_guard_mounts() {
  e7_mounts=$1 e7_target=$2 e7_fs=$3 e7_device=$4
  case "$e7_fs" in ext4|ntfs|btrfs|xfs|f2fs|apfs) ;; *) return 1 ;; esac
  printf '%s\n' "$e7_mounts" | grep -Eq '^/dev/disk[^[:space:]]* on / \(hfs,' || return 1
  printf '%s\n' "$e7_mounts" | awk -v want="$e7_device on $e7_target (macfuse_$e7_fs," \
    'index($0, want) == 1 { found = 1 } END { exit !found }'
}

e7_git_fixture() {
  e7_source=$1/source
  mkdir -p "$e7_source/nested" || return 1
  printf 'first line\n' > "$e7_source/nested/report.txt" || return 1
  printf '\000\001\002\377' > "$e7_source/payload.bin" || return 1
  (cd "$e7_source" && git init -q && git add nested/report.txt payload.bin &&
    GIT_AUTHOR_DATE='2001-01-01T00:00:00 +0000' GIT_COMMITTER_DATE='2001-01-01T00:00:00 +0000' \
      git -c user.name='E7 fixture' -c user.email='e7@example.invalid' commit -qm seed)
}

e7_git_workload() {
  e7_source=$1 e7_dest=$2
  git clone -q --no-hardlinks "$e7_source" "$e7_dest" || return 1
  (cd "$e7_dest" && git checkout -q -b e7-work &&
    printf 'second line\n' >> nested/report.txt && git add nested/report.txt &&
    GIT_AUTHOR_DATE='2001-01-02T00:00:00 +0000' GIT_COMMITTER_DATE='2001-01-02T00:00:00 +0000' \
      git -c user.name='E7 fixture' -c user.email='e7@example.invalid' commit -qm update &&
    git gc --prune=now && git fsck --full)
}

e7_git_result() {
  e7_repo=$1
  (cd "$e7_repo" || exit 1
   git fsck --full >/dev/null || exit 1
   git diff --exit-code HEAD -- >/dev/null || exit 1
   e7_status=$(git status --porcelain) || exit 1
   test -z "$e7_status" || exit 1
   e7_report=$(git hash-object nested/report.txt) || exit 1
   e7_payload=$(git hash-object payload.bin) || exit 1
   e7_want_report=$(printf 'first line\nsecond line\n' | git hash-object --stdin) || exit 1
   e7_want_payload=$(printf '\000\001\002\377' | git hash-object --stdin) || exit 1
   test "$e7_report" = "$e7_want_report" && test "$e7_payload" = "$e7_want_payload" || exit 1
   git rev-parse HEAD && git ls-tree -r HEAD &&
     printf '%s\n%s\n' "$e7_report" "$e7_payload")
}
