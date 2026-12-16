#!/bin/sh
# A guest-only, no-Erase probe of Disk Utility's Accessibility control tree.
set -eu
out="$PWD/erase-spike-out"
aqua=/usr/local/bin/guest-macosx-aqua
mkdir -p "$out"
sudo -n -E /usr/bin/python -B -E erase-spike/image-device.py --check-guest
"$aqua" /usr/bin/open -a '/Applications/Utilities/Disk Utility.app'
sleep 4
query() {
    "$aqua" /usr/bin/osascript -e 'with timeout of 15 seconds' \
        -e 'tell application "System Events" to tell process "Disk Utility" to get entire contents of window 1' \
        -e 'end timeout'
}
if query > "$out/ui-before.txt" 2>&1; then
    printf '%s\n' 'Disk Utility already reachable; no permission changed.'
else
    # Do not grant access for other errors (e.g., missing app or window).
    grep -F 'osascript is not allowed assistive access. (-1719)' "$out/ui-before.txt"
    db='/Library/Application Support/com.apple.TCC/TCC.db'
    sudo -n /bin/test -f "$db"
    sudo -n /usr/bin/sqlite3 "$db" \
      "INSERT OR REPLACE INTO access (service, client, client_type, allowed, prompt_count, csreq) VALUES ('kTCCServiceAccessibility', '/usr/bin/osascript', 1, 1, 1, NULL);"
    sudo -n /usr/bin/sqlite3 "$db" \
      "SELECT service, client, client_type, allowed FROM access WHERE service='kTCCServiceAccessibility' AND client='/usr/bin/osascript' AND client_type=1;" > "$out/ui-permission.txt"
    sudo -n /usr/bin/killall tccd || :
fi
rc=0
query > "$out/ui-after.txt" 2>&1 || rc=$?
"$aqua" /usr/sbin/screencapture -x "$out/disk-utility.png" || :
/bin/cat "$out/ui-after.txt"
exit "$rc"
