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
mode=${LINUXFS_GUI_ERASE_MODE:-confirm-only}
case "$mode" in confirm-only|ext4|ntfs) ;; *) exit 2 ;; esac
printf '%s' "$mode" > "$out/ui-mode.txt"
/usr/sbin/diskutil listFilesystems > "$out/ui-filesystems-before.txt"
# Confirm-only uses refusing stand-ins; live jobs stage native formatter payloads.
stage=$(mktemp -d /var/tmp/linuxfs-ui-stage.XXXXXX)
sh build/fs-bundles.sh --version 0 --out "$stage" --with-formatters
for fs in ext4 ntfs; do
    src="$stage/macfuse_$fs.fs"
    dst="/System/Library/Filesystems/macfuse_$fs.fs"
    if [ "$mode" = confirm-only ]; then
        [ ! -e "$dst" ]
        mkdir "$src/Contents/Resources"
        printf '#!/bin/sh\nexit 1\n' > "$src/Contents/Resources/newfs_linuxfs_$fs"
        chmod 755 "$src/Contents/Resources/newfs_linuxfs_$fs"
        sudo -n /usr/bin/ditto "$src" "$dst"
        sudo -n /usr/sbin/chown -R root:wheel "$dst"
    else
        built="formatter-stage$dst/Contents"
        dest="$dst/Contents"
        [ -f "$dest/Info.plist" ]
        sudo -n /usr/bin/install -o root -g wheel -m 644 "$built/Info.plist" "$dest/Info.plist"
        case $fs in
            ext4) executable=mke2fs; data=mke2fs.conf ;;
            ntfs) executable=mkntfs; data= ;;
        esac
        for file in "$executable" "newfs_linuxfs_$fs"; do
            sudo -n /usr/bin/install -o root -g wheel -m 755 "$built/Resources/$file" "$dest/Resources/$file"
        done
        if [ -n "$data" ]; then
            sudo -n /usr/bin/install -o root -g wheel -m 644 "$built/Resources/$data" "$dest/Resources/$data"
        fi
    fi
done
/usr/sbin/diskutil listFilesystems > "$out/ui-filesystems-registered.txt"
grep -F 'Linux ext4 (linuxfs)' "$out/ui-filesystems-registered.txt"
grep -F 'Windows NTFS (linuxfs)' "$out/ui-filesystems-registered.txt"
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
    limit=25
    [ "$mode" = confirm-only ] || limit=125
    for attempt in $(/usr/bin/jot "$limit"); do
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
if [ "$mode" = confirm-only ]; then
    scratch_identity > "$out/ui-scratch-after.txt"
    /usr/bin/cmp "$out/ui-scratch.txt" "$out/ui-scratch-after.txt"
    grep -Fx 'Confirmation (not accepted):' "$out/ui-after.txt"
else
    grep -Fx 'Confirmation (accepted):' "$out/ui-after.txt"
    sudo -n -E /usr/bin/python -B -E erase-spike/disk-utility-export.py "$mode" "$out/ui-scratch.txt" > "$out/ui-export.txt" 2>&1 || {
        /bin/cat "$out/ui-export.txt" >&2
        exit 1
    }
    /usr/bin/gzip "${out:?}/$mode.img"
fi
grep -q '^OK:' "$out/ui-after.txt"
