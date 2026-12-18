#!/bin/sh
# Host-side extent policy tests; no device access.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/linuxfs-media-test.XXXXXX")
trap 'rm -f "$work/media-test" "$work/media-gpt-test"; rmdir "$work"' EXIT
"${CC:-cc}" -std=c99 -Wall -Wextra -Werror -I"$root/tools" \
    "$root/tests/media-test.c" "$root/tools/media.c" -o "$work/media-test"
"$work/media-test"
"${CC:-cc}" -std=c99 -Wall -Wextra -Werror -I"$root/tools" \
    "$root/tests/media-gpt-test.c" "$root/tools/media-gpt.c" -o "$work/media-gpt-test"
"$work/media-gpt-test"

sh "$root/tests/media-formatter-test.sh"
