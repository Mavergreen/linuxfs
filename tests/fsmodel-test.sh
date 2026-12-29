#!/bin/sh
# platform: host-agnostic -- needs python 2.7 or 3
#   usage: fsmodel-test.sh [DIR]   tests/lib/fsmodel.py itself, in a new folder in DIR (default TMPDIR), which it leaves there: what is right passes, each fault
#                                planted is found, one is cut down to a few operations, and on a macFUSE volume (here a stand-in mount table,
#                                on a Mac) several programs at once are refused unless LINUXFS_DISPOSABLE_GUEST=1. DIR is on a filesystem
#                                with hard links and xattrs, never on a macFUSE volume. TAP; exit 0 all right, 1 not, 2 misuse.
set -u
[ $# -gt 0 ] || set -- "${TMPDIR:-/tmp}"
[ $# -eq 1 ] && [ -d "$1" ] || { echo "usage: fsmodel-test.sh DIR" >&2; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd)
D=$(mktemp -d "$(cd "$1" && pwd -P)/fsmodel-test.XXXXXX") || exit 1
PY=$(command -v python2.7 || command -v python3) || { echo "fsmodel-test.sh: no python" >&2; exit 1; }
fs=ext4; [ "$(uname -s)" != Darwin ] || fs=hfs
n=0 bad=0
is() { # WHAT WANTED-EXIT TEXT-WANTED COMMAND...
  what=$1 want=$2 text=$3; shift 3; n=$((n + 1))
  "$@" > "$D/said" 2>&1; rc=$?
  if [ $rc = "$want" ] && grep -q -e "$text" "$D/said"; then echo "ok $n - $what"
  else bad=1; echo "not ok $n - $what (exit $rc)"; cut -c1-300 "$D/said" | sed 's/^/# /'; fi
}
model() { c=$1; shift; "$PY" -B "$HERE/lib/fsmodel.py" "$c" --fs $fs --out "$D" "$@"; }
mkdir "$D/v"
is 'what is right passes' 0 '^ok 1' model run --seed 1 --ops 600 "$D/v"
for p in rename-copies write-rounds list-drops xattr-lies; do
  is "planted: $p is found" 1 '^not ok 1' model run --where "$p" --plant $p --seed 1 --ops 2000 "$D/v"
done
is 'planted: write-rounds is found with one program' 1 '^not ok 1' model run --where alone --plant write-rounds --procs 1 --seed 1 --ops 2000 "$D/v"
is 'planted: write-rounds is cut down' 0 '^ok 1' model minimize --plant write-rounds "$D/v" "$D/alone-1.ops" "$D/less.ops"
is '... to under 10 operations' 0 . awk '/^\[/ { n++ } END { print n; exit !(n && n < 10) }' "$D/less.ops"
if [ "$(uname -s)" = Darwin ]; then
  mkdir "$D/bin"; printf '#!/bin/sh\necho "linuxfs@img on %s (macfuse_ext4, local)"\n' "$D/v" > "$D/bin/mount"; chmod +x "$D/bin/mount"
  PATH=$D/bin:$PATH; export PATH; unset LINUXFS_DISPOSABLE_GUEST
  { echo '{"fs": "any", "procs": 2}'; echo '[0, "mkdir", "a"]'; } > "$D/two.ops"
  no='throwaway guest'
  is 'macFUSE, no guest: several programs are refused' 2 "$no" model run --seed 1 --ops 20 "$D/v"
  is 'macFUSE, no guest: a replay by two is refused' 2 "$no" model replay --procs 1 "$D/v" "$D/two.ops"
  is 'macFUSE, no guest: minimizing by two is refused' 2 "$no" model minimize --procs 1 "$D/v" "$D/two.ops" "$D/none.ops"
  is 'macFUSE, no guest: --also is refused' 2 "$no" model run --procs 1 --also true --seed 1 --ops 20 "$D/v"
  is 'macFUSE, no guest: one program runs' 0 'by 1 processes' model run --procs 1 --seed 1 --ops 20 "$D/v"
  LINUXFS_DISPOSABLE_GUEST=1; export LINUXFS_DISPOSABLE_GUEST
  is 'macFUSE, a guest: several programs run' 0 'by 3 processes' model run --seed 1 --ops 20 "$D/v"
fi
echo "1..$n"; exit $bad
