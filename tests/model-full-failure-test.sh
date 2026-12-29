#!/bin/sh
# platform: host-agnostic, no FUSE mount required
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/tests/lib/model-full-failure.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/model-full-failure-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
mkdir "$T/out"
mkdir "$T/bundles"
model_unique_fs_args ext4 ntfs ext4-1k
if model_unique_fs_args ext4 ntfs ext4; then
  echo 'not ok - duplicate FS arguments accepted' >&2; exit 1
fi
model_full_paths_fresh ext4 "$T/out" "$T/bundles"
printf 'old run\n' > "$T/out/linux-ext4-full.log"
if model_full_paths_fresh ext4 "$T/out" "$T/bundles"; then
  echo 'not ok - stale operation log admitted' >&2; exit 1
fi
rm "$T/out/linux-ext4-full.log"
printf 'image bytes\000after zero' > "$T/source.img"
printf 'daemon\n' > "$T/said"
printf 'checker\n' > "$T/check"
printf 'operations\n' > "$T/full.log"
model_full_failure ext4 "$T/source.img" "$T/said" "$T/check" "$T/full.log" "$T/out" 'full oracle failed'
gzip -dc "$T/out/linux-ext4/image.img.gz" | cmp - "$T/source.img"
cmp "$T/said" "$T/out/linux-ext4/daemon.log"
cmp "$T/check" "$T/out/linux-ext4/checker.log"
cmp "$T/full.log" "$T/out/linux-ext4/operations.log"
grep -Fx 'full oracle failed' "$T/out/linux-ext4/reason" >/dev/null
test -f "$T/out/linux-ext4/complete"
if model_full_failure ext4 "$T/source.img" "$T/said" "$T/check" "$T/full.log" "$T/out" collision 2>/dev/null; then
  echo 'not ok - existing evidence overwritten' >&2; exit 1
fi
grep -Fx 'full oracle failed' "$T/out/linux-ext4/reason" >/dev/null
if model_full_failure exfat "$T/absent.img" "$T/said" "$T/check" "$T/full.log" "$T/out" missing 2>/dev/null; then
  echo 'not ok - missing image accepted' >&2; exit 1
fi
test ! -e "$T/out/linux-exfat/complete"
: > "$T/retain-failed"
model_full_cleanup_work "$T" 2>/dev/null
test -f "$T/source.img"
test -f "$T/retain-failed"
rm "$T/retain-failed"
model_full_cleanup_work "$T"
test ! -e "$T"
echo 'ok - full failure bundle and failed retention are explicit'
echo '1..1'
