#!/bin/sh
set -eu
L=/usr/local/mavergreen/linuxfs/bin/linuxfs
fixture="$PWD/erase-spike-out/apfs.img.gz"
w=$(mktemp -d /var/tmp/linuxfs-apfs-readonly.XXXXXX)
w=$(cd "$w" && pwd -P)
image="$w/apfs.img"
point="$w/mnt"
/usr/bin/gzip -dc "$fixture" > "$image"
mkdir "$point"
probe=/usr/local/mavergreen/linuxfs/libexec/linuxfs-probe
"$probe" "$image"
[ "$("$probe" "$image")" = "$(printf 'apfs\tSPIKETEST\t\tnocase')" ]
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
