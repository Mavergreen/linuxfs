#!/bin/sh
# platform: host-agnostic -- on the Linux host (build/linux-host.sh, LINUX_HOST_FUSE=1), building lklfuse if need be
#   usage: apfs-fixtures-race-linux.sh
#          tests/apfs-fixtures-linux.sh, with its looks at the mount point made as late as they can be: each ls or
#          stat of a path that is mounted waits (up to 3 s) for that mount to come down first, and lklfuse's process
#          outlives its unmount by 1 s. A refused mount (no password, a wrong one) is up only while lklfuse boots
#          LKL, so its readiness check must still report the refusal, not the empty directory left behind; it must
#          pass as it does unhurried. Skips (77) off Linux or without /dev/fuse. Builds lklfuse (LKLFUSE, default
#          /work/gate0-linux/out/lklfuse) when it is missing.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LKLFUSE=${LKLFUSE:-/work/gate0-linux/out/lklfuse}
test "$(uname -s)" = Linux || { echo "apfs-fixtures-race-linux.sh: Linux host only" >&2; exit 77; }
test -c /dev/fuse || { echo "apfs-fixtures-race-linux.sh: no /dev/fuse (LINUX_HOST_FUSE=1?)" >&2; exit 77; }
if test ! -x "$LKLFUSE"; then
  sh "$ROOT/build/build-lkl-linux.sh" "$(dirname "$LKLFUSE")" > "${TMPDIR:-/tmp}/apfs-race-build.log" 2>&1 &&
    test -x "$LKLFUSE" || { echo "apfs-fixtures-race-linux.sh: building lklfuse failed:" >&2; tail -20 "${TMPDIR:-/tmp}/apfs-race-build.log" >&2; exit 1; }
fi
W=$(mktemp -d /tmp/apfs-race.XXXXXX)
trap 'rm -rf "$W"' EXIT
n=0 bad=0
ok() { n=$((n + 1)); if test "$1" = 0; then echo "ok $n - $2"; else echo "not ok $n - $2"; bad=1; fi; }

mkdir "$W/bin"
for c in ls stat; do
  real=$(command -v "$c")
  # spec: tests/apfs-fixtures-linux.sh mount_it -- a look at the mount point that lands just after a refused mount came
  #       down: what an unlucky schedule does to it now and then, done every time (each wait bounded at 3 s)
  cat > "$W/bin/$c" <<EOF
#!/bin/sh
for a do
  grep -q " \$a fuse" /proc/mounts || continue
  i=0; while grep -q " \$a fuse" /proc/mounts && test \$i -lt 30; do sleep 0.1; i=\$((i + 1)); done
  grep -q " \$a fuse" /proc/mounts || echo "$c \$a" >> "$W/late"
done
exec "$real" "\$@"
EOF
  chmod +x "$W/bin/$c"
done
# platform: lklfuse goes on after its unmount (fuse_destroy, lkl_cleanup), so a look at its pid can still find it there
cat > "$W/lklfuse" <<EOF
#!/bin/sh
"$LKLFUSE" "\$@"; r=\$?; sleep 1; exit \$r
EOF
chmod +x "$W/lklfuse"

PATH=$W/bin:$PATH LKLFUSE=$W/lklfuse sh "$ROOT/tests/apfs-fixtures-linux.sh" > "$W/out" 2>&1; rc=$?
test $rc = 0 && ! grep -q '^not ok' "$W/out"; r=$?; ok $r "apfs-fixtures-linux.sh passes with each look at a mount point late (exit $rc)"
test $r = 0 || sed 's/^/#   /' "$W/out"
test -s "$W/late"; ok $? "and some look did come just after a mount came down ($(sort -u "$W/late" 2>/dev/null | sed 's|/tmp/[^ ]*|MNT|' | sort -u | tr '\n' ' '))"
echo "1..$n"; exit $bad
