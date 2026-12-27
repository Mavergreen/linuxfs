#!/bin/sh
# platform: host-agnostic
#   usage: label-bounds-test.sh
#          No label check reads past its label's end (tests/label-bounds-test.c): linuxfs's own (tools/fsrules.c) and those the APFS and
#          Btrfs formatters are built with (build/apfs/generator.c, build/btrfs/format.c).
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
D=$(mktemp -d "${TMPDIR:-/tmp}/label-bounds-test.XXXXXX") || exit 1
trap 'rm -rf "${D:?}"' EXIT
bad=0
"${CC:-cc}" -std=gnu99 -O0 -Wall -Werror -DFSRULES -I"$ROOT/tools" -o "$D/fsrules" "$ROOT/tests/label-bounds-test.c" "$ROOT/tools/fsrules.c" || exit 1
"$D/fsrules" fsrules || bad=1
for f in build/apfs/generator.c build/btrfs/format.c; do
  { echo '#include <stddef.h>'; sed -n '/^static int valid_label(/,/^}/p' "$ROOT/$f"; } > "$D/valid-label.h"
  "${CC:-cc}" -std=gnu99 -O0 -Wall -Werror -I"$D" -o "$D/own" "$ROOT/tests/label-bounds-test.c" || exit 1
  "$D/own" "$f" || bad=1
done
exit $bad
