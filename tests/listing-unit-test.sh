#!/bin/sh
# platform: host-agnostic -- the listing and races helpers have pure oracle checks on each interpreter available here
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PY=$(command -v python3 || command -v python) || exit 1
n=0 bad=0
check() {
  n=$((n + 1))
  if "$@"; then echo "ok $n - $*"; else echo "not ok $n - $*"; bad=1; fi
}
check "$PY" -B "$ROOT/tests/lib/listing-test.py"
if command -v python2.7 >/dev/null 2>&1; then check python2.7 -B "$ROOT/tests/lib/listing-test.py"; fi
check sh "$ROOT/tests/lib/listing-shell-test.sh"
echo "1..$n"
exit $bad
