#!/bin/sh
# platform: Linux privileged build container with /dev/fuse and loop mounts
# usage: e6-linux-ext2-mount-test.sh LKLFUSE OUTROOT
set -eu
test "$#" -eq 2 || { echo 'usage: e6-linux-ext2-mount-test.sh LKLFUSE OUTROOT' >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
binary=$1 out=$2
mkdir -p "$out"
artifact=$(python3 -B "$root/tests/lib/e6-linux-maker.py" --variant ext2_basic "$out/maker")
sh "$root/tests/lib/e6-linux-native.sh" "$artifact" >"$out/native.log" 2>&1
echo 'ok 1 - native ext2 maker has no journal and matches manifest and checker'
cp -a "$artifact" "$out/journal-substitute"
mkfs.ext3 -q -F "$out/journal-substitute/disk.img"
if sh "$root/tests/lib/e6-linux-native.sh" "$out/journal-substitute" >"$out/journal-substitute.log" 2>&1; then
    echo 'not ok 2 - ext3 journal image passed as ext2 fixture'
    exit 1
fi
grep -q 'ext2 fixture differs from measured feature set' "$out/journal-substitute.log"
echo 'ok 2 - an ext3 journal image cannot stand in for ext2'
cp -a "$artifact" "$out/ext4-substitute"
mkfs.ext4 -q -F -O '^has_journal' "$out/ext4-substitute/disk.img"
if sh "$root/tests/lib/e6-linux-native.sh" "$out/ext4-substitute" >"$out/ext4-substitute.log" 2>&1; then
    echo 'not ok 3 - ext4 no-journal image passed as ext2 fixture'
    exit 1
fi
grep -q 'ext2 fixture differs from measured feature set' "$out/ext4-substitute.log"
echo 'ok 3 - an ext4 no-journal image cannot stand in for ext2'
python3 -B "$root/tests/lib/e6-linux-csum-trial.py" "$binary" "$artifact" "$out/real-trial"
grep -q '"status": "passed"' "$out/real-trial/result.json"
grep -q '"feature": "ext2 basic"' "$out/real-trial/result.json"
grep -q '^EROFS$' "$out/real-trial/write-refusal.log"
test -x "$out/real-trial/replay.sh"
echo 'ok 4 - pinned linuxfs reads ext2 fixture RO and refuses writes'
mkdir "$out/fake-bin"
cat >"$out/fake-bin/dumpe2fs" <<'EOF'
#!/bin/sh
case $E6_HEADER_MODE in
    trial-*)
        count=$(cat "$E6_HEADER_COUNT")
        count=$((count + 1))
        echo "$count" >"$E6_HEADER_COUNT"
        if test "$count" -eq 1; then exec "$E6_REAL_DUMPE2FS" "$@"; fi
        ;;
esac
case $E6_HEADER_MODE in
    unexpected|trial-unexpected)
        "$E6_REAL_DUMPE2FS" "$@" 2>&1 | sed '/^Filesystem features:/ s/$/ orphan_file/' ;;
    missing|trial-missing)
        "$E6_REAL_DUMPE2FS" "$@" 2>&1 | sed '/^Filesystem features:/d' ;;
esac
EOF
chmod +x "$out/fake-bin/dumpe2fs"
real_dumpe2fs=$(command -v dumpe2fs)
if PATH="$out/fake-bin:$PATH" E6_REAL_DUMPE2FS="$real_dumpe2fs" E6_HEADER_MODE=unexpected \
    sh "$root/tests/lib/e6-linux-native.sh" "$artifact" >"$out/unexpected-feature.log" 2>&1; then
    echo 'not ok 5 - an unmeasured ext2 feature token passed native check'
    exit 1
fi
grep -q 'ext2 fixture differs from measured feature set' "$out/unexpected-feature.log"
echo 'ok 5 - an unmeasured ext2 feature token is refused'
if PATH="$out/fake-bin:$PATH" E6_REAL_DUMPE2FS="$real_dumpe2fs" E6_HEADER_MODE=missing \
    sh "$root/tests/lib/e6-linux-native.sh" "$artifact" >"$out/missing-features.log" 2>&1; then
    echo 'not ok 6 - missing ext2 feature line passed native check'
    exit 1
fi
grep -q 'ext2 fixture differs from measured feature set' "$out/missing-features.log"
echo 'ok 6 - a missing ext2 feature line is refused'
for mode in trial-unexpected trial-missing; do
    echo 0 >"$out/$mode.count"
    if PATH="$out/fake-bin:$PATH" E6_REAL_DUMPE2FS="$real_dumpe2fs" \
        E6_HEADER_MODE="$mode" E6_HEADER_COUNT="$out/$mode.count" \
        python3 -B "$root/tests/lib/e6-linux-csum-trial.py" "$binary" "$artifact" "$out/$mode" \
        >"$out/$mode.log" 2>&1; then
        echo "not ok 7 - $mode passed trial header check"
        exit 1
    fi
    grep -q 'maker ext2 image differs from measured feature set' "$out/$mode.log"
    grep -q '"status": "failed"' "$out/$mode/result.json"
done
echo 'ok 7 - FUSE trial refuses extra and missing ext2 feature header'
echo '1..7'
