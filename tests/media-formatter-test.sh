#!/bin/sh
# Run the production admission code against a synthetic kernel on any host.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/linuxfs-admission.XXXXXX")
trap 'rm -f "$work/admission.h" "$work/test"; rmdir "$work"' EXIT
# Only the functions below the admission boundary need Darwin headers.
sed -n -e '/^enum { MOUNT_LIMIT/p' \
    -e '/^struct media_node {/,/^};/p' \
    -e '/^static const char \*disk_name(/,/^}/p' \
    -e '/^static int same_node(/,/^}/p' \
    -e '/^int media_darwin_open_formatter(/,/^}/p' \
    -e '/^int media_darwin_formatter_file(/,/^}/p' \
    "$root/tools/media-darwin.c" > "$work/admission.h"
"${CC:-cc}" -std=gnu99 -Wall -Wextra -Werror -I"$root/tools" -I"$work" \
    "$root/tests/media-formatter-test.c" -o "$work/test"
"$work/test"
