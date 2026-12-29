#!/bin/sh
# platform: privileged Linux container with native loop mounts and /dev/fuse
# usage: e6-btrfs-zstd-test.sh LKLFUSE OUTROOT
set -eu
test "$#" -eq 2 || { echo 'usage: e6-btrfs-zstd-test.sh LKLFUSE OUTROOT' >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
binary=$1 out=$2
mkdir -p "$out"
python3 -B "$root/tests/lib/e6-btrfs-zstd-proof-test.py" >"$out/proof-test.log"
echo 'ok 1 - Btrfs tree proof binds the target name and all zstd extents'
artifact=$(python3 -B "$root/tests/lib/e6-btrfs-zstd.py" make "$out/maker")
python3 -B "$root/tests/lib/e6-btrfs-zstd.py" native "$artifact" "$out/native"
echo 'ok 2 - native Btrfs maker, zstd extents, manifest and checker pass'
cp -a "$artifact" "$out/zlib-substitute"
mnt=$(mktemp -d "${TMPDIR:-/tmp}/e6-btrfs-zlib.XXXXXX")
mounted=0
finish() {
    rc=$?
    trap - EXIT
    if test "$mounted" -eq 1 && ! umount "$mnt"; then rc=1; fi
    if ! rmdir "$mnt"; then rc=1; fi
    if test "$rc" -ne 0; then echo "E6 zlib control retained at $out" >&2; fi
    exit "$rc"
}
trap finish EXIT
mount -o loop,rw,compress=zlib "$out/zlib-substitute/disk.img" "$mnt"
mounted=1
btrfs filesystem defragment -f -czlib "$mnt/payload/compressible.bin" >"$out/zlib-defrag.log" 2>&1
umount "$mnt"
mounted=0
btrfs check --readonly "$out/zlib-substitute/disk.img" >"$out/zlib-checker.log" 2>&1
grep -Eq '^found [0-9]+ bytes used, no error found$' "$out/zlib-checker.log"
mount -t btrfs -o loop,ro "$out/zlib-substitute/disk.img" "$mnt"
mounted=1
python3 -B "$root/tests/lib/e6-native-readback.py" "$mnt" "$artifact/manifest.json" >"$out/zlib-readback.log" 2>&1
umount "$mnt"
mounted=0
btrfs inspect-internal dump-tree -t 5 "$out/zlib-substitute/disk.img" >"$out/zlib-tree.log" 2>&1
grep -q 'extent compression 1 (zlib)' "$out/zlib-tree.log"
if python3 -B "$root/tests/lib/e6-btrfs-zstd.py" native "$out/zlib-substitute" "$out/zlib-native" >"$out/zlib-native.log" 2>&1; then
    echo 'not ok 3 - zlib extents passed the zstd native proof'; exit 1
fi
grep -q 'not zstd' "$out/zlib-native.log"
echo 'ok 3 - an image with the same bytes but zlib extents is refused'
python3 -B "$root/tests/lib/e6-btrfs-zstd.py" fuse "$binary" "$artifact" "$out/fuse"
grep -q '"status": "passed"' "$out/fuse/result.json"
grep -q '^EROFS$' "$out/fuse/write-refusal.log"
echo 'ok 4 - pinned linuxfs reads native Btrfs zstd file read-only'
mkdir "$out/poisoned-cache"
cp -a "$artifact" "$out/poisoned-cache/"
python3 -B - "$out/poisoned-cache/$(basename "$artifact")/manifest.json" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
original = p.read_text()
changed = original.replace('"variant": "btrfs-zstd"',
                           '"variant": "wrong", "variant": "btrfs-zstd"')
if changed == original:
    raise SystemExit('manifest variant was not found')
p.write_text(changed)
PY
if python3 -B "$root/tests/lib/e6-btrfs-zstd.py" make "$out/poisoned-cache" >"$out/poisoned-cache.log" 2>&1; then
    echo 'not ok 5 - duplicate manifest keys passed the maker cache check'
    exit 1
fi
grep -q 'duplicate manifest JSON key' "$out/poisoned-cache.log"
echo 'ok 5 - duplicate maker manifest keys are refused'
cat >"$out/fake-daemon" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$out/fake-daemon"
if python3 -B "$root/tests/lib/e6-btrfs-zstd.py" fuse "$out/fake-daemon" "$artifact" "$out/fake-trial" >"$out/fake-trial.log" 2>&1; then
    echo 'not ok 6 - daemon exit without a mount passed the trial'; exit 1
fi
grep -q 'FUSE mount did not become ready' "$out/fake-trial.log"
grep -q '"status": "failed"' "$out/fake-trial/result.json"
test -x "$out/fake-trial/replay.sh"
echo 'ok 6 - an exited daemon without a mount is red with replayable evidence'
echo '1..6'
