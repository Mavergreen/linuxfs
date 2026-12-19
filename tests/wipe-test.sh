#!/bin/sh
# platform: host-agnostic
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/linuxfs-wipe-test.XXXXXX")
trap 'rm -f "$work/wipe-test"; rmdir "$work"' EXIT
"${CC:-cc}" -std=c99 -Wall -Wextra -Werror -I"$root/tools" \
    "$root/tests/wipe-test.c" "$root/tools/wipe.c" -o "$work/wipe-test"
"$work/wipe-test"
