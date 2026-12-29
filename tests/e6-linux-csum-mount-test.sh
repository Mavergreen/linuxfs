#!/bin/sh
# platform: Linux privileged build container with /dev/fuse and loop mounts
# usage: e6-linux-csum-mount-test.sh LKLFUSE OUTROOT
set -eu
test "$#" -eq 2 || { echo 'usage: e6-linux-csum-mount-test.sh LKLFUSE OUTROOT' >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
binary=$1 out=$2
mkdir -p "$out"
artifact=$(python3 -B "$root/tests/lib/e6-linux-maker.py" --variant metadata_csum_seed "$out/maker")
mkdir "$out/fake-checker" "$out/staged-checker"
cat > "$out/fake-checker/e2fsck" <<'SH'
#!/bin/sh
test "${LC_ALL:-}" = C || { echo 'e2fsck locale was not pinned' >&2; exit 3; }
echo 'Fix? no'
exit 0
SH
chmod 755 "$out/fake-checker/e2fsck"
if PATH="$out/fake-checker:$PATH" sh "$root/tests/lib/e6-linux-native.sh" "$artifact" >"$out/native-unresolved.log" 2>&1; then
    echo 'not ok 1 - maker accepted unresolved e2fsck prompt with rc0'
    exit 1
fi
grep -q 'unresolved e2fsck' "$out/native-unresolved.log"
echo 'ok 1 - maker rejects rc0 with unresolved e2fsck prompt'
cat > "$out/fake-lklfuse" <<'SH'
#!/bin/sh
exit 0
SH
chmod 755 "$out/fake-lklfuse"
if python3 -B "$root/tests/lib/e6-linux-csum-trial.py" "$out/fake-lklfuse" "$artifact" "$out/fake-trial"; then
    echo 'not ok 1 - exited daemon without a mount was accepted'
    exit 1
fi
grep -q 'FUSE mount did not become ready' "$out/fake-trial/result.json"
echo 'ok 2 - an exited daemon without a mount is red and retains evidence'
cat > "$out/staged-checker/e2fsck" <<'SH'
#!/bin/sh
test "${LC_ALL:-}" = C || { echo 'e2fsck locale was not pinned' >&2; exit 3; }
count=$(cat "$E6_CHECK_COUNT" 2>/dev/null || echo 0)
count=$((count + 1))
echo "$count" > "$E6_CHECK_COUNT"
if [ "$count" -le 2 ]; then exec /usr/sbin/e2fsck "$@"; fi
echo 'Fix? no'
exit 0
SH
chmod 755 "$out/staged-checker/e2fsck"
if E6_CHECK_COUNT="$out/check-count" PATH="$out/staged-checker:$PATH" \
    python3 -B "$root/tests/lib/e6-linux-csum-trial.py" "$binary" "$artifact" "$out/post-unresolved"; then
    echo 'not ok 3 - linuxfs trial accepted unresolved e2fsck prompt with rc0'
    exit 1
fi
grep -q 'unresolved e2fsck' "$out/post-unresolved/result.json"
test "$(cat "$out/check-count")" -eq 3
echo 'ok 3 - post-FUSE checker rejects rc0 with unresolved prompt'
python3 -B "$root/tests/lib/e6-linux-csum-trial.py" "$binary" "$artifact" "$out/real-trial"
grep -q '"status": "passed"' "$out/real-trial/result.json"
test -s "$out/real-trial/native-before.log"
test -s "$out/real-trial/fuse-readback.log"
test -s "$out/real-trial/checker-after.log"
test -x "$out/real-trial/replay.sh"
echo 'ok 4 - pinned linuxfs RO mount matches maker manifest and refuses writes'
echo '1..4'
