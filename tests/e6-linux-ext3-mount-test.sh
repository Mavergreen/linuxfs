#!/bin/sh
# platform: Linux privileged build container with /dev/fuse and loop mounts
# usage: e6-linux-ext3-mount-test.sh LKLFUSE OUTROOT
set -eu
test "$#" -eq 2 || { echo 'usage: e6-linux-ext3-mount-test.sh LKLFUSE OUTROOT' >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
binary=$1 out=$2
mkdir -p "$out"
artifact=$(python3 -B "$root/tests/lib/e6-linux-maker.py" --variant ext3_journal "$out/maker")
sh "$root/tests/lib/e6-linux-native.sh" "$artifact" >"$out/native.log" 2>&1
echo 'ok 1 - native ext3 journal maker matches manifest and checker'
cp -a "$artifact" "$out/no-journal"
mkfs.ext2 -q -F "$out/no-journal/disk.img"
if sh "$root/tests/lib/e6-linux-native.sh" "$out/no-journal" >"$out/no-journal.log" 2>&1; then
    echo 'not ok 2 - ext2 image passed as ext3 journal fixture'
    exit 1
fi
grep -q 'missing has_journal feature' "$out/no-journal.log"
echo 'ok 2 - an ext2 image cannot stand in for the ext3 journal'
cp -a "$artifact" "$out/ext4-substitute"
mkfs.ext4 -q -F "$out/ext4-substitute/disk.img"
if sh "$root/tests/lib/e6-linux-native.sh" "$out/ext4-substitute" >"$out/ext4-substitute.log" 2>&1; then
    echo 'not ok 3 - ext4 image with a journal passed as an ext3 fixture'
    exit 1
fi
grep -q 'ext3 fixture differs from measured feature set' "$out/ext4-substitute.log"
echo 'ok 3 - ext4 journal feature alone cannot stand in for ext3'
python3 -B "$root/tests/lib/e6-linux-csum-trial.py" "$binary" "$artifact" "$out/real-trial"
grep -q '"status": "passed"' "$out/real-trial/result.json"
grep -q '"feature": "ext3 journal"' "$out/real-trial/result.json"
grep -q '^EROFS$' "$out/real-trial/write-refusal.log"
test -x "$out/real-trial/replay.sh"
echo 'ok 4 - pinned linuxfs reads ext3 journal fixture RO and refuses writes'
mkdir "$out/fake-bin"
cat >"$out/fake-bin/dumpe2fs" <<'EOF'
#!/bin/sh
if test "$E6_HEADER_MODE" = trial; then
    count=$(cat "$E6_HEADER_COUNT")
    count=$((count + 1))
    echo "$count" >"$E6_HEADER_COUNT"
    if test "$count" -eq 1; then exec "$E6_REAL_DUMPE2FS" "$@"; fi
fi
"$E6_REAL_DUMPE2FS" "$@" 2>&1 | sed '/^Filesystem features:/ s/$/ orphan_file/'
EOF
chmod +x "$out/fake-bin/dumpe2fs"
real_dumpe2fs=$(command -v dumpe2fs)
if PATH="$out/fake-bin:$PATH" E6_REAL_DUMPE2FS="$real_dumpe2fs" E6_HEADER_MODE=native \
    sh "$root/tests/lib/e6-linux-native.sh" "$artifact" >"$out/unexpected-feature.log" 2>&1; then
    echo 'not ok 5 - an unmeasured ext3 feature token passed native check'
    exit 1
fi
grep -q 'ext3 fixture differs from measured feature set' "$out/unexpected-feature.log"
echo 'ok 5 - an unmeasured ext3 feature token is refused'
echo 0 >"$out/trial-header.count"
if PATH="$out/fake-bin:$PATH" E6_REAL_DUMPE2FS="$real_dumpe2fs" \
    E6_HEADER_MODE=trial E6_HEADER_COUNT="$out/trial-header.count" \
    python3 -B "$root/tests/lib/e6-linux-csum-trial.py" "$binary" "$artifact" "$out/trial-header" \
    >"$out/trial-header.log" 2>&1; then
    echo 'not ok 6 - an unmeasured ext3 feature token passed trial check'
    exit 1
fi
grep -q 'maker ext3 image differs from measured feature set' "$out/trial-header.log"
grep -q '"status": "failed"' "$out/trial-header/result.json"
echo 'ok 6 - the FUSE trial refuses an unmeasured ext3 feature token'
echo '1..6'
