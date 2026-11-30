#!/bin/sh
# platform: host-agnostic -- on the Linux host (build/linux-host.sh, LINUX_HOST_FUSE=1), building lklfuse if need be
#   usage: apfs-fixtures-race-linux.sh [FIXTURES-DIR]
#          tests/lib/fuse-answers.sh's readiness check against a refused mount, its looks made as late as they can
#          be: the first ls or stat of the mount point waits for lklfuse's FUSE mount to go up and come down
#          again, and lklfuse's process outlives its unmount by 0.5 s. lklfuse refuses the encrypted volume of
#          FIXTURES-DIR (default tests/fixtures/apfs; apfs-fixtures-linux.sh's) with no password and with a wrong
#          one; its FUSE mount is up only while it boots LKL, and the check must never take the bare directory
#          left behind for that mount. Skips (77) off Linux or without /dev/fuse. Builds lklfuse (LKLFUSE, default
#          /work/gate0-linux/out/lklfuse) when it is missing.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
F=${1:-$ROOT/tests/fixtures/apfs}
LKLFUSE=${LKLFUSE:-/work/gate0-linux/out/lklfuse}
. "$ROOT/tests/lib/fuse-answers.sh"
test "$(uname -s)" = Linux || { echo "apfs-fixtures-race-linux.sh: Linux host only" >&2; exit 77; }
test -c /dev/fuse || { echo "apfs-fixtures-race-linux.sh: no /dev/fuse (LINUX_HOST_FUSE=1?)" >&2; exit 77; }
if test ! -x "$LKLFUSE"; then
  sh "$ROOT/build/build-lkl-linux.sh" "$(dirname "$LKLFUSE")" > "${TMPDIR:-/tmp}/apfs-race-build.log" 2>&1 &&
    test -x "$LKLFUSE" || { echo "apfs-fixtures-race-linux.sh: building lklfuse failed:" >&2; tail -20 "${TMPDIR:-/tmp}/apfs-race-build.log" >&2; exit 1; }
fi
W=$(mktemp -d /tmp/apfs-race.XXXXXX); MNT=$W/mnt; mkdir "$MNT"
pid=
trap 'fusermount3 -uz "$MNT" 2>/dev/null; test -z "$pid" || { kill -9 "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; }; rm -rf "$W"' EXIT
gzip -dc "$F/enc.img.gz" > "$W/enc.img" || exit 1
n=0 bad=0
ok() { n=$((n + 1)); if test "$1" = 0; then echo "ok $n - $2"; else echo "not ok $n - $2"; bad=1; fi; }

mkdir "$W/bin"
for c in ls stat; do
  real=$(command -v "$c")
  # spec: tests/lib/fuse-answers.sh fuse_answers -- a look at the mount point that lands just after a refused mount
  #       came down: what an unlucky schedule does to it now and then, done every time. The first look at a mount
  #       point once armed waits for its FUSE mount to go up (polled every 10 ms: a refusal stays up longer) and
  #       then come down; each wait is bounded at 3 s
  cat > "$W/bin/$c" <<EOF
#!/bin/sh
up() { grep -q " \$1 fuse" /proc/mounts; }
for a do
  test "\$a" = "$MNT" && rm "$W/armed" 2>/dev/null || continue
  i=0; until up "\$a" || test \$i -ge 300; do sleep 0.01; i=\$((i + 1)); done
  up "\$a" || continue
  i=0; while up "\$a" && test \$i -lt 300; do sleep 0.01; i=\$((i + 1)); done
  up "\$a" || echo "$c" >> "$W/late"
done
exec "$real" "\$@"
EOF
  chmod +x "$W/bin/$c"
done
# platform: lklfuse goes on after its unmount (fuse_destroy, lkl_cleanup), so a look at its pid can still find it there
cat > "$W/lklfuse" <<EOF
#!/bin/sh
"$LKLFUSE" "\$@"; r=\$?; sleep 0.5; exit \$r
EOF
chmod +x "$W/lklfuse"
PATH=$W/bin:$PATH

# spec: tests/apfs-fixtures-linux.sh mount_it -- its loop, the shims first on PATH: 0 if it took the mount as up
refused() {
  rm -f "$W/late"; : > "$W/armed"
  if test $# -ge 2; then "$W/lklfuse" -f -o "$1,passfd=5" "$W/enc.img" "$MNT" > "$W/log" 2>&1 5<<P &
$2
P
  else "$W/lklfuse" -f -o "$1" "$W/enc.img" "$MNT" > "$W/log" 2>&1 &
  fi
  pid=$!
  i=0; until fuse_answers "$MNT" "$pid"; do
    i=$((i + 1)); { test $i -le 200 && kill -0 "$pid" 2>/dev/null; } || { wait "$pid"; pid=; return 1; }; sleep 0.1
  done
  fusermount3 -uz "$MNT" 2>/dev/null; wait "$pid"; pid=
  return 0
}

refused type=apfs,ro; r=$?
test $r = 1 && grep -q 'Required key not available' "$W/log"; ok $? "no password: refused, though the look came late"
test -s "$W/late"; ok $? "and a look did come just after the mount came down ($(sort -u "$W/late" 2>/dev/null | tr '\n' ' '))"
refused type=apfs,ro wrong-password; r=$?
test $r = 1 && grep -q 'Key was rejected' "$W/log"; ok $? "a wrong password: refused, though the look came late"
test -s "$W/late"; ok $? "and a look did come just after the mount came down ($(sort -u "$W/late" 2>/dev/null | tr '\n' ' '))"
echo "1..$n"; exit $bad
