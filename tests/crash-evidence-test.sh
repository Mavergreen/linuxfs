#!/bin/sh
# platform: host-agnostic -- focused Linux FUSE failure artifact fixture
set -eu
[ "$(uname -s)" = Linux ] && [ -c /dev/fuse ] || exit 77
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/crash-evidence-test.XXXXXX")
trap 'rm -r "$T"' EXIT
mkdir "$T/keep"
printf '%s\n' '#!/bin/sh' 'exit 1' > "$T/fake-lklfuse"
chmod +x "$T/fake-lklfuse"
set +e
CRASH_EVIDENCE_ROOT="$T/keep" LKLFUSE="$T/fake-lklfuse" FUSE_UP_SECONDS=1 \
  sh "$ROOT/tests/crash-recorder-linux.sh" > "$T/run.log" 2>&1
rc=$?
set -e
set -- "$T"/keep/crash-recorder.*
if [ "$rc" -ne 0 ] && [ -d "$1" ] && [ -f "$1/fresh.img" ] && [ -f "$1/daemon.log" ] &&
   grep -Fq "EVIDENCE: $1" "$T/run.log"; then
  echo 'ok 1 - failed mounted run retains a named image and daemon log outside its scratch cleanup'
else
  echo 'not ok 1 - failed mounted run lost its named evidence'
  cat "$T/run.log"
  exit 1
fi
echo '1..1'
