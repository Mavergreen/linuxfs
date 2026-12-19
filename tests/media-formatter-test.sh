#!/bin/sh
# platform: host-agnostic
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/linuxfs-admission.XXXXXX")
trap 'rm -f "$work/admission.h" "$work/media-darwin-body.h" "$work/test" "$work/gate-test"; rmdir "$work"' EXIT
sed -n -e '/^enum { MOUNT_LIMIT/p' \
    -e '/^enum { EXLOCK_RETRIES/p' \
    -e '/^struct media_node {/,/^};/p' \
    -e '/^static const char \*disk_name(/,/^}/p' \
    -e '/^static int same_node(/,/^}/p' \
    -e '/^int media_darwin_open_formatter(/,/^}/p' \
    -e '/^int media_darwin_formatter_file(/,/^}/p' \
    "$root/tools/media-darwin.c" > "$work/admission.h"
"${CC:-cc}" -std=gnu99 -Wall -Wextra -Werror -I"$root/tools" -I"$work" \
    "$root/tests/media-formatter-test.c" "$root/tools/media.c" -o "$work/test"
"$work/test"
sed '/^#include /d' "$root/tools/media-darwin.c" > "$work/media-darwin-body.h"
"${CC:-cc}" -std=gnu99 -Wall -Wextra -Werror -I"$root/tools" -I"$work" \
    "$root/tests/media-gate-test.c" "$root/tools/media.c" "$root/tools/wipe.c" -o "$work/gate-test"
"$work/gate-test"
