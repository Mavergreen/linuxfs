#!/bin/sh
# Throwaway CI experiment. Never run this workflow script on the host Mac.
set -eu
run=${LINUXFS_ERASE_SPIKE_RUN:?missing workflow run ID}
sudo -n -E /usr/bin/python -E erase-spike/image-device.py --check-guest
out="$PWD/erase-spike-out"
mkdir "$out"
printf '%s\n' "$run" > "$out/ci-attempt.txt"
collect() {
    rc=$?
    trap - EXIT
    if ! sudo -n /usr/bin/syslog -F std -k Sender linuxfs-erase-spike -k LinuxfsEraseProbe "$run" > "$out/formatter-argv.txt" 2> "$out/formatter-query-errors.txt"; then
        printf '%s\n' 'ASL query failed; formatter evidence unavailable' > "$out/formatter-status.txt"
        rc=1
    else
        for fs in ext4 ntfs; do
            if grep -Fq "fs=$fs refusing to format" "$out/formatter-argv.txt" && grep -Fq "fs=$fs argv[" "$out/formatter-argv.txt"; then
                printf '%s\n' "$fs: stub refusal and arguments captured"
            else
                printf '%s\n' "$fs: ASL query succeeded but no complete stub receipt; stub may not have run or logs may be lost"
                rc=1
            fi
        done > "$out/formatter-status.txt"
    fi
    /bin/cat "$out/formatter-status.txt"
    exit "$rc"
}
trap collect EXIT
work=$(mktemp -d /var/tmp/erase-invoke.XXXXXX)
sh erase-spike/stage.sh build/fs-bundles.sh "$work/bundles"
pb=/usr/libexec/PlistBuddy
for fs in ext4 ntfs; do
    case "$fs" in
        ext4) guid=0FC63DAF-8483-4772-8E79-3D69D8477DE4 ;;
        ntfs) guid=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7 ;;
    esac
    bundle="$work/bundles/linuxfs_erase_spike_$fs.fs"
    dest="/System/Library/Filesystems/${bundle##*/}"
    plist="$bundle/Contents/Info.plist"
    "$pb" -c 'Add :FSMediaTypes dict' -c "Add :FSMediaTypes:$guid dict" \
        -c "Add :FSPersonalities:EraseSpike-$fs:FSFormatMaximumSize integer 68719476736" "$plist"
    plutil -lint "$plist"
    formatter="$bundle/Contents/Resources/newfs_erase_spike"
    {
        printf '#!/bin/sh\nfs=%s\nrun=%s\n' "$fs" "$run"
        printf '%s\n' 'log() { /usr/bin/syslog -s -k Sender linuxfs-erase-spike LinuxfsEraseProbe "$run" Level Notice Message "$1"; }' \
            'i=0; for arg do' '  i=$((i + 1))' '  log "fs=$fs argv[$i]=<$arg>" || exit 43' 'done' \
            'log "fs=$fs refusing to format ($# arguments)" || exit 43' \
            'echo "Erase Spike: stub refused to format" >&2' 'exit 42'
    } > "$formatter"
    [ ! -e "$dest" ] && [ ! -L "$dest" ] || exit 1
    sudo -n /usr/bin/ditto "$bundle" "$dest"
    sudo -n /usr/sbin/chown -R root:wheel "$dest"
done
/usr/sbin/diskutil listFilesystems > "$out/formats.txt"
for fs in ext4 ntfs; do grep -q "^EraseSpike-$fs " "$out/formats.txt"; done

status=0
for fs in ext4 ntfs; do
    if ! sudo -n -E /usr/bin/python -E erase-spike/image-device.py --erase "$fs" > "$out/$fs.txt" 2>&1; then
        status=1
    fi
    /bin/cat "$out/$fs.txt"
done
exit "$status"
