#!/bin/sh
# platform: host-agnostic -- on the Linux host (build/linux-host.sh, LINUX_HOST_FUSE=1), building lklfuse if need be
#   usage: apfs-fixtures-race-linux.sh [FIXTURES-DIR]
#          tests/lib/fuse-answers.sh's readiness check (fuse_up) against a refused mount, its looks made as late as
#          they can be: the first stat (or ls) of the mount point waits for lklfuse's FUSE mount to go up and come
#          down again, and lklfuse's process outlives its unmount by 0.5 s. lklfuse refuses the encrypted volume of
#          FIXTURES-DIR (default tests/fixtures/apfs; apfs-fixtures-linux.sh's) with no password and with a wrong
#          one; its FUSE mount is up only while it boots LKL, and the check must never take the bare directory
#          left behind for that mount. When the test cannot arrange that late look (the mount never seen going up
#          and down within 10 s each), it fails saying so, apart from the check's own verdict. Skips (77) off Linux
#          or without /dev/fuse. Builds lklfuse (LKLFUSE, default /work/gate0-linux/out/lklfuse) when it is missing.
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
trap 'fusermount3 -uz "$MNT" 2>/dev/null; test -z "$pid" || { kill -9 "$(cat "$W/real" 2>/dev/null)" "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; }; rm -rf "$W"' EXIT
gzip -dc "$F/enc.img.gz" > "$W/enc.img" || exit 1
n=0 bad=0
ok() { n=$((n + 1)); if test "$1" = 0; then echo "ok $n - $2"; else echo "not ok $n - $2"; bad=1; fi; }

mkdir "$W/bin"
# spec: tests/lib/fuse-answers.sh fuse_answers -- a look at the mount point that lands just after a refused mount
#       came down: what an unlucky schedule does to it now and then, done every time. The first look at the mount
#       point once armed waits for its FUSE mount to go up (polled every 10 ms: a refusal stays up 0.3 s or more)
#       and then come down, each wait bounded at 10 s, and says in $W/late how that went. stat is fuse_answers' look;
#       ls was the second look of the two-look check this replaced, shimmed so that check fails here too
for c in ls stat; do
  real=$(command -v "$c")
  cat > "$W/bin/$c" <<EOF
#!/bin/sh
up() { grep -q " \$1 fuse" /proc/mounts; }
for a do
  test "\$a" = "$MNT" && rm "$W/armed" 2>/dev/null || continue
  i=0; until up "\$a" || test \$i -ge 1000; do sleep 0.01; i=\$((i + 1)); done
  up "\$a" || { echo "never saw it go up" >> "$W/late"; continue; }
  i=0; while up "\$a" && test \$i -lt 1000; do sleep 0.01; i=\$((i + 1)); done
  if up "\$a"; then echo "never saw it come down" >> "$W/late"; else echo "late $c" >> "$W/late"; fi
done
exec "$real" "\$@"
EOF
  chmod +x "$W/bin/$c"
done
# platform: lklfuse goes on after its unmount (fuse_destroy, lkl_cleanup), so a look at its pid can still find it
#           there; the real lklfuse's pid goes in $W/real, for the trap
cat > "$W/lklfuse" <<EOF
#!/bin/sh
"$LKLFUSE" "\$@" & echo \$! > "$W/real"; wait \$!; r=\$?; sleep 0.5; exit \$r
EOF
chmod +x "$W/lklfuse"
# spec: tests/lib/fuse-answers.sh fuse_up -- its whole wait outlasts the shim's two (10 s each)
FUSE_UP_SECONDS=30
PATH=$W/bin:$PATH

# spec: tests/apfs-fixtures-linux.sh mount_it -- the shims first on PATH: 0 if fuse_up took the mount as up
refused() {
  rm -f "$W/late"; : > "$W/armed"
  if test $# -ge 2; then "$W/lklfuse" -f -o "$1,passfd=5" "$W/enc.img" "$MNT" > "$W/log" 2>&1 5<<P &
$2
P
  else "$W/lklfuse" -f -o "$1" "$W/enc.img" "$MNT" > "$W/log" 2>&1 &
  fi
  pid=$!
  if fuse_up "$MNT" "$pid"; then r=0; fusermount3 -uz "$MNT" 2>/dev/null; else r=1; fi
  ! kill -0 "$pid" 2>/dev/null || kill -9 "$(cat "$W/real")" "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; rm -f "$W/real"; pid=
  return $r
}
# spec: apfs-fixtures-race-linux.sh refused -- whether the shim made its late look: a check of the test, not of fuse_up
arranged() { case $(cat "$W/late" 2>/dev/null) in "late stat" | "late ls") return 0 ;; *) return 1 ;; esac; }

refused type=apfs,ro; r=$?
arranged; ok $? "the test could arrange the race: its look came just after the refused mount came down ($(cat "$W/late" 2>/dev/null | tr '\n' ' '))"
test $r = 1 && grep -q 'Required key not available' "$W/log"; ok $? "no password: refused, though the look came late"
refused type=apfs,ro wrong-password; r=$?
arranged; ok $? "the test could arrange the race: its look came just after the refused mount came down ($(cat "$W/late" 2>/dev/null | tr '\n' ' '))"
test $r = 1 && grep -q 'Key was rejected' "$W/log"; ok $? "a wrong password: refused, though the look came late"
echo "1..$n"; exit $bad
