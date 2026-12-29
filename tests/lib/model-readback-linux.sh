#!/bin/sh
# platform: host-agnostic -- Linux only; native kernel readback needs root and APFS uses a labeled Linux lklfuse fallback
#   usage: model-readback-linux.sh EVIDENCE FS...
#          EVIDENCE has FS.img.gz and manifests/linux-FS/*.json from a clean model-linux.sh unmount and checker.
#          Native Linux drivers read ext4, btrfs, xfs, f2fs, ntfs3, exfat and vfat; no absent driver is silently replaced.
#          APFS needs MODEL_READBACK_LKLFUSE, a weaker second Linux lklfuse read through FUSE.
set -u
[ "$(uname -s)" = Linux ] && [ "$(id -u)" = 0 ] || { echo 'model-readback-linux.sh: Linux root required' >&2; exit 2; }
[ $# -ge 2 ] && [ -d "$1" ] || { echo 'usage: model-readback-linux.sh EVIDENCE FS...' >&2; exit 2; }
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
D=$(cd "$1" && pwd); shift
W=$(mktemp -d /tmp/model-readback.XXXXXX) || exit 1
M=$(mktemp -d /tmp/model-readback-mnt.XXXXXX) || exit 1
pid= n=0 bad=0 mounted=0
command -v timeout >/dev/null || { echo 'model-readback-linux.sh: timeout is required' >&2; exit 2; }
ok() { n=$((n + 1)); echo "ok $n - $1"; }
notok() { n=$((n + 1)); echo "not ok $n - $1"; bad=1; }
down() {
  [ "$mounted" -eq 1 ] || grep -q " $M " /proc/mounts || return 0
  if [ -n "$pid" ]; then
    timeout -k 5s 120s fusermount3 -u "$M" || return 1
    i=0
    while kill -0 "$pid" 2>/dev/null; do
      i=$((i + 1)); [ "$i" -le 1200 ] || return 1
      sleep 0.1
    done
    wait "$pid" || return 1
  else
    timeout -k 5s 120s umount "$M" || return 1
  fi
  mounted=0 pid=
}
cleanup() {
  if down; then rm -rf "$W"; rmdir "$M"; else echo "# still mounted: kept $W and $M" >&2; fi
}
trap cleanup EXIT
for fs in "$@"; do
  type=${fs%%-*}; [ "$type" != ntfs ] || type=ntfs3
  where=${MODEL_READBACK_WHERE:-linux-$fs}
  pair=$D/manifests/$where
  if [ ! -f "$D/$where.img.gz" ] || [ ! -d "$pair" ]; then
    notok "$fs: image or manifest directory missing"; continue
  fi
  if ! timeout -k 5s 120s python3 -I "$ROOT/tests/lib/model-bundle.py" check "$D" "$fs" "$where" > "$W/bundle.log" 2>&1; then
    cat "$W/bundle.log"; notok "$fs: checked image and exact manifest set differ"; continue
  fi
  first=$(find "$pair" -maxdepth 1 -name '*.json' -print -quit)
  if [ -z "$first" ]; then notok "$fs: no checked manifest"; continue; fi
  if ! gzip -dc "$D/$where.img.gz" > "$W/img"; then notok "$fs: image decompresses"; continue; fi
  before=$(sha256sum "$W/img" | cut -d ' ' -f 1)
  if [ "$type" = apfs ]; then
    if [ ! -x "${MODEL_READBACK_LKLFUSE:-}" ]; then notok "$fs: APFS needs a Linux lklfuse fallback reader (weaker than native)"; continue; fi
    "${MODEL_READBACK_LKLFUSE}" -f -o type=apfs,ro "$W/img" "$M" > "$W/daemon.log" 2>&1 & pid=$!
    i=0
    while ! grep -q " $M " /proc/mounts; do
      i=$((i + 1)); if [ "$i" -gt 300 ] || ! kill -0 "$pid" 2>/dev/null; then
        tail -n 20 "$W/daemon.log"; notok "$fs: APFS fallback mounts read only"; kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; pid=; break
      fi
      sleep 0.1
    done
    [ -n "$pid" ] || continue
    mounted=1
    echo '# APFS readback uses Linux lklfuse, a weaker fallback than a native kernel reader'
  else
    case $type in ext4|btrfs|xfs|f2fs|ntfs3|exfat|vfat) ;; *) notok "$fs: no native reader type"; continue ;; esac
    modprobe "$type" 2>/dev/null || :
    if ! grep -qw "$type" /proc/filesystems; then notok "$fs: native $type driver unavailable"; continue; fi
    if ! timeout -k 5s 120s mount -t "$type" -o ro,loop "$W/img" "$M" > "$W/mount.log" 2>&1; then
      cat "$W/mount.log"; notok "$fs: native $type read-only mount"; continue
    fi
    mounted=1
  fi
  for manifest in "$pair"/*.json; do
    if ! timeout -k 5s 120s python3 -I - "$manifest" "${fs%%-*}" "$where" <<'PY'
import json, sys
with open(sys.argv[1], encoding='utf-8') as f:
    m = json.load(f)
if m.get('fs') != sys.argv[2] or m.get('where') != sys.argv[3]:
    raise SystemExit('manifest belongs to another filesystem or mount path')
PY
    then notok "$fs: manifest identity matches image"; continue; fi
    if timeout -k 5s 120s python3 -I "$ROOT/tests/lib/fsmodel-readback.py" "$manifest" "$M" > "$W/read.log" 2>&1; then
      ok "$fs: ${manifest##*/} is read by Linux ($type)"
    else
      cat "$W/read.log"; notok "$fs: ${manifest##*/} differs under Linux ($type)"
    fi
  done
  if down; then ok "$fs: read-only reader unmounts"; else notok "$fs: read-only reader unmounts"; break; fi
  after=$(sha256sum "$W/img" | cut -d ' ' -f 1)
  if [ "$before" = "$after" ]; then ok "$fs: reader did not change image"; else notok "$fs: reader changed image"; fi
done
echo "1..$n"
exit "$bad"
