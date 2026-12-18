#!/bin/sh
# Verify the live namespace. Erase can leave old bytes in unallocated space.
set -eu
[ "$#" -ge 2 ] && [ "$#" -le 3 ] && [ -f "$2" ] && [ ! -L "$2" ] || exit 2
export LC_ALL=C
mode=$1
image=$(realpath "$2")
phase=${3-before}
case "$phase" in
    initial) label=PREVIOUS; file=previous.txt; contents=PREVIOUS-VOLUME ;;
    before) label=SPIKETEST; file='' ;;
    after) label=SPIKETEST; file=erase-check; contents=LINUXFS-ERASE ;;
    *) exit 2 ;;
esac
case "$mode:$phase:$(stat -c %s "$image")" in
    *:*:268394496|ntfs:before:266338304|ntfs:after:266338304) ;;
    *) exit 1 ;;
esac
[ "$(blkid -p -s TYPE -o value "$image")" = "$mode" ]
[ "$(blkid -p -s LABEL -o value "$image")" = "$label" ]
uuid=$(blkid -p -s UUID -o value "$image")
[ -n "$uuid" ]
pre=$(sha256sum "$image")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
case "$mode" in
    ext4)
        debugfs -R 'ls -p /' "$image" >"$work/list"
        grep -q '^/2/[^/]*/[^/]*/[^/]*/\./' "$work/list"
        if [ -n "$file" ]; then
            debugfs -R "cat /$file" "$image" >"$work/read"
        fi ;;
    ntfs)
        ntfsls -a -s "$image" >"$work/list"
        grep -Fxq '$MFT' "$work/list"
        if [ -n "$file" ]; then
            ntfscat "$image" "/$file" >"$work/read"
        fi ;;
    f2fs)
        fsck.f2fs --dry-run -t "$image" >"$work/list" 2>&1
        grep -Fq 'valid_inode_count matched with CP' "$work/list"
        if grep -Ei '^Info: Corrupted|\[fail' "$work/list"; then exit 1; fi
        if [ -n "$file" ]; then
            ino=$(awk -v name="$file" '$1=="|--" && $2==name && $3=="<ino" && $4=="=" {print $5}' "$work/list")
            printf '%s\n' "$ino" | grep -Eq '^0x[[:xdigit:]]+>,$'
            (
                cd "$work"
                printf 'Y\n' | dump.f2fs -i "${ino%>,}" "$image" >dump.log
                [ -f "lost_found/$file" ] && [ ! -L "lost_found/$file" ] || exit 1
                cat "lost_found/$file" >read
            )
        fi ;;
    *) exit 2 ;;
esac
if [ "$phase" != initial ]; then
    if grep -Fi previous.txt "$work/list"; then exit 1; else [ "$?" = 1 ]; fi
fi
if [ -n "$file" ]; then
    grep -Fq "$file" "$work/list"
    printf '%s\n' "$contents" | cmp - "$work/read"
fi
[ "$pre" = "$(sha256sum "$image")" ]
printf '%s\n' "$mode $phase namespace checked, $label $uuid"
