#!/bin/sh
# platform: macOS-only -- stat -f %d is BSD stat's device number, which cli/linuxfs puts in a lock's name
#   usage: login-lock-darwin.sh
#          tests/smoke-mavericks.sh login_lock names the lock cli/linuxfs takes for an attached image, whole disk or partition.
set -u
here=$(cd "$(dirname "$0")" && pwd) sm=$(cd "$(dirname "$0")" && pwd)/smoke-mavericks.sh
T=$(mktemp -d "${TMPDIR:-/tmp}/login-lock.XXXXXX") || exit 1
trap 'rm -rf "${T:?}"' EXIT
bad=0
expect() { _what=$1; shift; if "$@"; then echo "ok - $_what"; else echo "not ok - $_what"; bad=1; fi; }
smoke_fn() { awk -v n="$1() " 'index($0, n) == 1 { p = 1; print; if ($0 !~ /[{] *(#.*)?$/) exit; next } p { print } p && /^}/ { exit }' "$sm"; }
# spec: cli/linuxfs image_lock -- the before-login held-lock case holds the lock the CLI takes for $dev (cli/linuxfs image_lock: a disk hdiutil
#   attached from an image takes the image file's lock, -sN for a partition), never the first file in _linuxfs's lock
#   directory, which every root mount since login now fills
ll_d=/private/var/db/linuxfs/Library/Caches/dev.mavergreen.linuxfs/locks
: > "$T/ll.img"
# spec: cli/linuxfs image_lock -- the CLI's own lines name the expected lock: image_lock, and cmd_mount's whole-disk and -sN derivation
#   (cli/linuxfs: whole=${blk%s[0-9]*}, then lockname=...-s${blk##*s} for a partition), image_of standing in for hdiutil
cli_lock() { (blk=$1; eval "$(grep '^image_lock()' "$here/../cli/linuxfs")"; image_of() { echo "$T/ll.img"; }
  eval "$(grep -E '^ *whole=\$\{blk%s\[0-9\]\*\}; img=\$\(image_of "\$whole"\)$' "$here/../cli/linuxfs")"
  eval "$(grep -E '^ *lockname=\$\(image_lock "\$img"\); \[ "\$whole" = "\$blk" \] \|\| lockname=' "$here/../cli/linuxfs")"
  echo "$lockname"); }
ll() { (eval "$(smoke_fn login_lock)"; login_lock "$@"); }
expect smoke_login_lock_cli_lines test "$(cli_lock /dev/disk2s1)" != "$(cli_lock /dev/disk2)" -a -n "$(cli_lock /dev/disk2)"
expect smoke_login_lock_whole test "$(ll "$T/ll.img" /dev/disk2)" = "$ll_d/linuxfs-$(cli_lock /dev/disk2).lock"
expect smoke_login_lock_partition test "$(ll "$T/ll.img" /dev/disk2s1)" = "$ll_d/linuxfs-$(cli_lock /dev/disk2s1).lock"
rm -f "$T/ll.img"
exit $bad
