#!/bin/sh
# platform: host-agnostic -- Linux build container only
#   usage: hostile-hiber-linux.sh
#          Traced whole-parse mutation of the NTFS hibercheck-only path.
set -u
[ "$(uname -s)" = Linux ] || exit 77
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LKLFUSE=${LKLFUSE:-/work/gate0-linux/out/lklfuse}
[ -x "$LKLFUSE" ] || { echo "hostile-hiber-linux.sh: no $LKLFUSE" >&2; exit 1; }
PYTHONDONTWRITEBYTECODE=1 python3 -I "$ROOT/tests/lib/hostile-hiber-test.py" || exit 1
W=$(mktemp -d "${TMPDIR:-/tmp}/hostile-hiber.XXXXXX") || exit 1
good=0
finish() {
  if [ "$good" = 1 ]; then rm -rf "${W:?}"; return; fi
  echo "# hostile-hiber: retained $W"
  if [ -n "${HOSTILE_KEEP:-}" ]; then
    mkdir -p "$HOSTILE_KEEP/hiber-setup-failure"
    cp -a "$W/." "$HOSTILE_KEEP/hiber-setup-failure/"
    echo "# hostile-hiber: external evidence $HOSTILE_KEEP/hiber-setup-failure"
  fi
}
trap finish EXIT
cc -shared -fPIC -O2 -Wall -Wextra -Werror -o "$W/trace.so" "$ROOT/tests/lib/hiber-readtrace.c" -ldl || exit 1
truncate -s 64M "$W/clean.img"
mkntfs -q -F -Q -L Windows "$W/clean.img" > "$W/mkntfs.log" 2>&1 || exit 1
{ printf hibr; head -c 65532 /dev/zero; } > "$W/hiber.sys"
cp "$W/clean.img" "$W/hiber.img"
ntfscp -q "$W/hiber.img" "$W/hiber.sys" hiberfil.sys || exit 1
before=$(sha256sum "$W/clean.img" | cut -d ' ' -f 1)
LD_PRELOAD="$W/trace.so" HIBER_TRACE_IMAGE="$W/clean.img" \
  python3 -c 'import os,sys; fd=os.open(sys.argv[1], os.O_RDWR); os.pwrite(fd, b"X", 0)' "$W/clean.img" > "$W/write-attempt.log" 2>&1
rc=$?
after=$(sha256sum "$W/clean.img" | cut -d ' ' -f 1)
if [ "$rc" = 126 ] && [ "$before" = "$after" ]; then
  echo 'ok 1 - image-FD write attempt exits 126 before changing a byte'
else
  echo "not ok 1 - image-FD write attempt: exit $rc (want 126), unchanged: $([ "$before" = "$after" ] && echo yes || echo no)"
  exit 1
fi
LD_PRELOAD="$W/trace.so" HIBER_TRACE_IMAGE="$W/clean.img" \
  python3 -c 'import os,sys; fd=os.open(sys.argv[1], os.O_RDWR); os.ftruncate(fd, 4096)' "$W/clean.img" > "$W/truncate-attempt.log" 2>&1
rc=$?
after=$(sha256sum "$W/clean.img" | cut -d ' ' -f 1)
if [ "$rc" = 126 ] && [ "$before" = "$after" ]; then
  echo 'ok 2 - image-FD truncate attempt exits 126 before changing a byte'
else
  echo "not ok 2 - image-FD truncate attempt: exit $rc (want 126), unchanged: $([ "$before" = "$after" ] && echo yes || echo no)"
  exit 1
fi
chmod 444 "$W/clean.img" "$W/hiber.img"
if python3 -c 'import sys; open(sys.argv[1], "r+b")' "$W/clean.img" > "$W/write-open.log" 2>&1; then
  echo 'not ok 1 - hibercheck image is writable'; exit 1
else
  echo 'ok 1 - hibercheck image refuses writable open'
fi
before=$(sha256sum "$W/clean.img" | cut -d ' ' -f 1)
LD_PRELOAD="$W/trace.so" HIBER_TRACE_IMAGE="$W/clean.img" HIBER_TRACE="$W/no-such-dir/trace" \
  timeout 15 "$LKLFUSE" -o type=ntfs3,hibercheck "$W/clean.img" > "$W/trace-failure.log" 2>&1
rc=$?
after=$(sha256sum "$W/clean.img" | cut -d ' ' -f 1)
if [ "$rc" = 125 ] && [ "$before" = "$after" ]; then
  echo 'ok 1 - unreadable trace path stops hibercheck before a false green'
else
  echo "not ok 1 - unreadable trace path: exit $rc (want 125), unchanged image: $([ "$before" = "$after" ] && echo yes || echo no)"
  exit 1
fi
python3 -I "$ROOT/tests/lib/hostile-hiber.py" "$LKLFUSE" "$W/trace.so" "$W" "$W"
r=$?
[ "$r" = 0 ] && good=1
exit "$r"
