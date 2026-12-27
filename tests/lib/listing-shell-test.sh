#!/bin/sh
# platform: host-agnostic
set -eu
T=$(mktemp -d /private/tmp/listing-shell.XXXXXX 2>/dev/null || mktemp -d /tmp/listing-shell.XXXXXX) || exit 1
trap 'rm -rf "$T"' EXIT
HERE=$(cd "$(dirname "$0")/.." && pwd)
mkdir "$T/tests" "$T/bin" "$T/work"
ln -s "$HERE/lib" "$T/tests/lib"
cat > "$T/bin/linuxfs" <<'EOF'
#!/bin/sh
echo "$1" >> "$LOG"
case $1 in
  mount) touch "$TMPDIR/up"; [ "$FAULT" != mount ] ;;
  unmount) rm -f "$TMPDIR/up" ;;
esac
EOF
chmod +x "$T/bin/linuxfs"
export TMPDIR="$T" LOG="$T/log" LINUXFS_PREFIX="$T" LKLFUSE="$T/bin/linuxfs"
cat > "$T/stubs" <<'SH2'
uname() { echo "$OS"; }
id() { echo 501; }
defaults() { :; }
mount() { if [ -f "$TMPDIR/up" ]; then echo "disk on $M (fuse)"; fi; }
mktemp() {
if [ "$1" != -d ]; then command mktemp "$1"; return; fi
  case "$FAULT:${2:-}" in
    W:*listing.XXXXXX|M:*mnt.XXXXXX|C:*own.XXXXXX) return 1 ;;
  esac
  command mktemp -d "$TMPDIR/work/path.XXXXXX"
}
chmod() { [ "$FAULT" != chmod ]; }
gzip() { [ "$FAULT" != image ]; }
fusermount3() { echo unsafe >> "$LOG"; }
rmdir() { echo rmdir >> "$LOG"; }
rm() {
  if [ -f "$TMPDIR/up" ]; then echo unsafe >> "$LOG"; fi
}
child() {
  case "$FAULT" in
    skip|todo) printf 'ok 1 - only one # %s reason\n1..1\n' "$FAULT" ;;
    silent) return 1 ;;
    partial) printf 'ok 1 - only one\n1..2\n' ;;
    *) printf 'ok 1 - complete\n1..1\n' ;;
  esac
}
python3() { child; }
SH2
sed -e '/^set -u$/r '"$T/stubs" -e 's|\[ -c /dev/fuse \]|true|' "$HERE/listing-linux.sh" > "$T/tests/linux"
sed -e '/^set -u$/r '"$T/stubs" -e 's|\${4:+arch "-$4"} /usr/bin/python2.7|child|' -e 's|/usr/bin/python2.7|child|' -e 's|\${LINUXFS_DISPOSABLE_GUEST:-0}|1|' "$HERE/listing-darwin.sh" > "$T/tests/darwin"
bad=0
for FAULT in W M C chmod mount image silent partial skip todo good; do
  export FAULT
  : > "$LOG"
  rm -f "$T/up"
  case "$FAULT" in
    W|M|C|chmod)
      sed '/^listing() /,$d' "$T/tests/linux" > "$T/tests/allocation"
      OS=Linux sh -f "$T/tests/allocation" ext4 > "$T/out" 2>&1 && result=ok || result=fail ;;
    *)
      OS=Darwin sh "$T/tests/darwin" "$T" ext4 > "$T/out" 2>&1 && result=ok || result=fail ;;
  esac
  want=fail
  if [ "$FAULT" = good ]; then want=ok; fi
  if [ "$result" != "$want" ] || grep -q unsafe "$LOG" || { [ "$FAULT" = image ] && grep -q '^mount$' "$LOG"; }; then
    echo "failed $FAULT"; cat "$LOG" "$T/out"; bad=1
  fi
done
exit "$bad"
