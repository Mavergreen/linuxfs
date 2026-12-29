#!/bin/sh
# platform: host-agnostic -- late-log fixture runs in the Linux build container
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d /work/tmp/fault-mounted-test.XXXXXX) || exit 1
trap 'rm -rf "$T"' EXIT HUP INT TERM
cat > "$T/fake-lklfuse" <<'EOF'
#!/bin/sh
printf '1 read EIO\n' > "$LINUXFS_FAULT_LOG"
sleep 2
printf 'late malformed record\n' >> "$LINUXFS_FAULT_LOG"
EOF
chmod +x "$T/fake-lklfuse"
set +e
FAULT_TMP_ROOT="$T" LKLFUSE="$T/fake-lklfuse" sh "$ROOT/tests/fault-mounted-linux.sh" > "$T/out" 2>&1
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  cat "$T/out"
  echo 'not ok 1 - late malformed log was accepted'
  exit 1
fi
grep -q 'wrong call or injection at ordinal 2' "$T/out" || {
  cat "$T/out"
  echo 'not ok 1 - late malformed log was not the reason for refusal'
  exit 1
}
echo 'ok 1 - a late malformed record is refused after daemon completion'
echo '1..1'
