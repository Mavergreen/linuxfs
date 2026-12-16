#!/bin/sh
set -eu
[ "$#" -eq 1 ] && [ -f "$1" ] || exit 2
img=$1
[ "$(blkid -p -s TYPE -o value "$img")" = f2fs ]
[ "$(blkid -p -s LABEL -o value "$img")" = SPIKETEST ]
uuid=$(blkid -p -s UUID -o value "$img")
[ -n "$uuid" ] && [ "$uuid" != 00000000-0000-0000-0000-000000000000 ]
pre=$(sha256sum "$img")
report=$(mktemp)
trap 'rm -f "$report"' EXIT
status=0
fsck.f2fs --dry-run "$img" > "$report" 2>&1 || status=$?
cat "$report"
[ "$status" -eq 0 ]
if grep -Ei '^Info: Corrupted|\[fail' "$report"; then exit 1; fi
[ "$pre" = "$(sha256sum "$img")" ]
printf '%s\n' 'F2FS Linux type, label, non-nil UUID and non-mutating checker passed'
