#!/bin/sh
# Install the pinned baseline and candidate in one disposable guest. Do not erase or mount.
set -eu
mkdir -p upgrade-out
exec >upgrade-out/upgrade.txt 2>&1
/usr/bin/sw_vers
id=dev.mavergreen.linuxfs
base=6.18.0.20261205-mavericks.8
candidate=6.18.0.20261205-mavericks.9002
if /usr/sbin/pkgutil --pkg-info "$id"; then
    echo 'refusing a guest with an existing linuxfs receipt' >&2
    exit 1
fi
/usr/bin/shasum -a 256 -c <<EOF
df56935b84a3e7b38a8ee9e0ecc27f39be079499b0242336990a2b68efafa93e  dist/linuxfs-$base.pkg
212003e721d8a793de1680fa01d9a2038995611ef86560059d4e21c7db0e6c4c  dist/linuxfs-$candidate.pkg
EOF
sh deps/install.sh
install_and_read() {
    sudo -n /usr/sbin/installer -pkg "dist/linuxfs-$1.pkg" -target /
    /usr/sbin/pkgutil --pkg-info "$id" > "upgrade-out/receipt-$1.txt"
    awk -v version="$1" '$1=="version:" && $2==version {ok=1} END {exit !ok}' "upgrade-out/receipt-$1.txt"
    /usr/sbin/diskutil listFilesystems > "upgrade-out/formats-$1.txt"
}
require_formats() {
    wanted=$1
    listing=$2
    for format in 'Linux ext4 (linuxfs)' 'Windows NTFS (linuxfs)' 'Linux F2FS (linuxfs)'; do
        if /usr/bin/grep -F -- "$format" "$listing"; then found=present; else found=absent; fi
        [ "$found" = "$wanted" ] || { echo "$format is $found (expected $wanted)" >&2; exit 1; }
    done
    if /usr/bin/grep -Fi 'APFS (linuxfs)' "$listing"; then
        echo 'unexpected APFS Erase registration' >&2
        exit 1
    fi
}
install_and_read "$base"
require_formats absent "upgrade-out/formats-$base.txt"
install_and_read "$candidate"
require_formats present "upgrade-out/formats-$candidate.txt"
L=/usr/local/mavergreen/linuxfs/bin/linuxfs
"$L" prefs > upgrade-out/prefs.txt
for name in NTFSTakeover APFSWrite; do
    awk -v name="$name" '$1==name && $2=="off" {ok=1} END {exit !ok}' upgrade-out/prefs.txt
done
printf '%s\n' 'Upgrade kept NTFS takeover and APFS writes off; all three Erase choices appeared'
