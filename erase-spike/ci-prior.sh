#!/bin/sh
# Linux fixture only. Never pass a target path to a formatter from the caller.
set -eu
[ "$#" -eq 1 ] || exit 2
mode=$1
case "$mode" in ext4|ntfs|f2fs) ;; *) exit 2 ;; esac
export LC_ALL=C
check=$(dirname "$0")/ci-check-prior.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
(
    cd "$work"
    mkdir payload
    printf '%s\n' PREVIOUS-VOLUME >payload/previous.txt
    truncate -s 268394496 prior.img
    [ -f prior.img ] && [ ! -L prior.img ] || exit 1
    case "$mode" in
        ext4)
            mkfs.ext4 -q -L PREVIOUS -d payload prior.img
            e2fsck -fn prior.img ;;
        ntfs)
            # -F is confined to the newly created private regular file.
            mkntfs -F -Q -L PREVIOUS -s 512 -p 40 prior.img
            ntfscp prior.img payload/previous.txt /previous.txt
            ntfsfix -n prior.img ;;
        f2fs)
            mkfs.f2fs -q -l PREVIOUS prior.img
            sload.f2fs -f payload prior.img ;;
    esac
) >&2
sh "$check" "$mode" "$work/prior.img" initial >&2
cat "$work/prior.img"
