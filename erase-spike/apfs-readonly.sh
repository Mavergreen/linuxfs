#!/bin/sh
# Check default APFS mount policy on the previously verified regular-file fixture.
set -eu
mkdir -p scout-out
exec >scout-out/apfs-readonly.txt 2>&1
/usr/bin/sw_vers
if /usr/sbin/pkgutil --pkg-info dev.mavergreen.linuxfs; then
    echo 'refusing to reuse a guest with an existing linuxfs receipt' >&2
    exit 1
fi
pkg=dist/linuxfs-6.18.0.20261205-mavericks.9002.pkg
fixture=fixture/apfs.img.gz
/usr/bin/shasum -a 256 -c <<EOF
212003e721d8a793de1680fa01d9a2038995611ef86560059d4e21c7db0e6c4c  $pkg
d1c915118fa6f712788dffd5cef294ac425deba236f51077a8d996a2ff395c0f  $fixture
EOF
sh deps/install.sh
sudo -n /usr/sbin/installer -pkg "$pkg" -target /
/usr/sbin/pkgutil --pkg-info dev.mavergreen.linuxfs
L=/usr/local/mavergreen/linuxfs/bin/linuxfs
"$L" prefs | tee scout-out/apfs-prefs.txt
awk '$1=="APFSWrite" && $2=="off" {ok=1} END {exit !ok}' scout-out/apfs-prefs.txt
w=$(mktemp -d /var/tmp/linuxfs-apfs-readonly.XXXXXX)
w=$(cd "$w" && pwd -P)
image="$w/apfs.img"
point="$w/mnt"
/usr/bin/gzip -dc "$fixture" > "$image"
mkdir "$point"
/usr/bin/shasum -a 256 "$image" > "$w/before.sha256"
underlying=$(/usr/bin/stat -f %d "$point")
"$L" mount "$image" "$point"
(
    cd "$point"
    [ "$(/usr/bin/stat -f %d .)" != "$underlying" ]
    /usr/bin/python -B -E - <<'PY'
import errno, os, sys
try:
    fd = os.open('linuxfs-apfs-readonly-probe', os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0600)
except OSError as err:
    if err.errno != errno.EROFS:
        raise
    print('APFS default mount refused creation with EROFS')
else:
    os.close(fd)
    sys.exit('APFS default mount accepted creation')
PY
)
"$L" unmount "$point"
for attempt in $(/usr/bin/jot 15); do
    if [ "$(/usr/bin/stat -f %d "$point")" = "$underlying" ]; then break; fi
    sleep 1
done
[ "$(/usr/bin/stat -f %d "$point")" = "$underlying" ]
/usr/bin/shasum -a 256 -c "$w/before.sha256"
printf '%s\n' 'APFS read-only mount, unmount and unchanged image verified'
