#!/bin/sh
# Guest-only Disk Utility probe on the attested fixed scratch disk.
set -eu
sudo -n -E /usr/bin/python -B -E erase-spike/image-device.py --check-guest
out="$PWD/erase-spike-out"
aqua=/usr/local/bin/guest-macosx-aqua
mkdir -p "$out"
scratch_identity() {
    sudo -n -E /usr/bin/python -B -E erase-spike/disk-utility-identity.py "$@"
}
scratch_identity > "$out/ui-scratch.txt"
scratch_identity "$LINUXFS_ERASE_SPIKE_RUN" > "$out/ui-app-identity.txt"
/usr/bin/cmp "$out/ui-scratch.txt" "$out/ui-app-identity.txt"
printf '%s' "$LINUXFS_ERASE_SPIKE_RUN" > "$out/ui-run.txt"
mode=${LINUXFS_GUI_ERASE_MODE:?missing test format}
case "$mode" in ext4|ntfs|f2fs|btrfs) ;; *) exit 2 ;; esac
case "${LINUXFS_ERASE_TRANSPORT:?}" in
    gui-volume)
        [ "$mode" = btrfs ]
        printf '%s' btrfs-volume > "$out/ui-mode.txt" ;;
    gui) printf '%s' "$mode" > "$out/ui-mode.txt" ;;
    *) exit 2 ;;
esac
# Read the installed formatter tools. Do not replace any package payload.
fsroot=/System/Library/Filesystems
"$fsroot/macfuse_ext4.fs/Contents/Resources/mke2fs" -V > "$out/ui-formatter-versions.txt" 2>&1
"$fsroot/macfuse_ntfs.fs/Contents/Resources/mkntfs" -V >> "$out/ui-formatter-versions.txt" 2>&1
"$fsroot/macfuse_f2fs.fs/Contents/Resources/mkfs.f2fs" -V >> "$out/ui-formatter-versions.txt" 2>&1
/usr/sbin/diskutil listFilesystems > "$out/ui-filesystems-registered.txt"
grep -F 'Linux ext4 (linuxfs)' "$out/ui-filesystems-registered.txt"
grep -F 'Windows NTFS (linuxfs)' "$out/ui-filesystems-registered.txt"
grep -F 'Linux F2FS (linuxfs)' "$out/ui-filesystems-registered.txt"
app="$out/EraseReadOnly.app"
result="$out/ui-app-result.txt"
app_id=dev.mavergreen.linuxfs.erase-readonly-spike
/usr/bin/osacompile -o "$app" erase-spike/disk-utility-inspect.applescript
plist="$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $app_id" "$plist" 2>/dev/null ||
    /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string $app_id" "$plist"
# The base guest has no developer tools / codesign_allocate. The scoped
# TCC rule below uses the dedicated bundle identifier on this throwaway VM.
"$aqua" /usr/bin/open -a '/Applications/Utilities/Disk Utility.app'
sleep 4
query() {
    /bin/rm -f "$result"
    "$aqua" /usr/bin/open -n -a "$app"
    for attempt in $(/usr/bin/jot 125); do
        if [ -s "$result" ]; then return 0; fi
        sleep 1
    done
    return 1
}
query || { printf '%s\n' 'read-only scout app did not return' >&2; exit 1; }
/bin/mv "$result" "$out/ui-before.txt"
if ! grep -q '^OK:' "$out/ui-before.txt"; then
    grep -Fx 'ERROR -25211: EraseReadOnly is not allowed assistive access.' "$out/ui-before.txt"
    db='/Library/Application Support/com.apple.TCC/TCC.db'
    sudo -n /bin/test -f "$db"
    sudo -n /usr/bin/sqlite3 "$db" \
      "INSERT OR REPLACE INTO access (service, client, client_type, allowed, prompt_count, csreq) VALUES ('kTCCServiceAccessibility', '$app_id', 0, 1, 1, NULL);"
    sudo -n /usr/bin/sqlite3 "$db" \
      "SELECT service, client, client_type, allowed FROM access WHERE service='kTCCServiceAccessibility' AND client='$app_id' AND client_type=0;" > "$out/ui-permission.txt"
    sudo -n /usr/bin/killall tccd || :
    query || { printf '%s\n' 'scout app did not return after grant' >&2; exit 1; }
    /bin/mv "$result" "$out/ui-after.txt"
else
    /bin/cp "$out/ui-before.txt" "$out/ui-after.txt"
fi
"$aqua" /usr/sbin/screencapture -x "$out/disk-utility.png" || :
/bin/cat "$out/ui-after.txt"
grep -q '^OK:' "$out/ui-after.txt"
grep -Fx 'Confirmation (accepted):' "$out/ui-after.txt"
sudo -n -E /usr/bin/python -B -E erase-spike/disk-utility-export.py "$mode" "$out/ui-scratch.txt" > "$out/ui-export.txt" 2>&1 || {
    /bin/cat "$out/ui-export.txt" >&2
    exit 1
}
/usr/bin/gzip "${out:?}/$mode.img"
