#!/bin/sh
# platform: host-agnostic
#   usage: data-integrity-coverage-test.sh
#          What keeps tests/data-integrity.sh worth its name, with nothing mounted: its checker calls a file right that is right, and
#          wrong when a block landed elsewhere, a byte changed, the end is missing, or a deleted name is back; and every filesystem
#          and mount path linuxfs has is one its CI job tests. Which mount options are right is not asked here.
set -u
HERE=$(cd "$(dirname "$0")" && pwd) ROOT=$(cd "$(dirname "$0")/.." && pwd)
W=$(mktemp -d "${TMPDIR:-/tmp}/integrity-coverage.XXXXXX") || exit 1
trap 'rm -rf "${W:?}"' EXIT
n=0 bad=0
ok() { n=$((n + 1)); if [ "$1" = 0 ]; then echo "ok $n - $2"; else echo "not ok $n - $2"; bad=1; fi; }
pys=; for py in python3 /usr/bin/python2.7; do ! command -v "$py" > /dev/null || pys="$pys $py"; done
[ -n "$pys" ]; ok $? "there is a python to test with:$pys"
for py in $pys; do
  rm -rf "${W:?}/d" "${W:?}/s"; mkdir "$W/d" "$W/s"
  "$py" - "$HERE/lib" "$W" <<'P'
import json, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import integrity as I
ops = [['w', 'f', 1, 0, 200000], ['w', 'f', 2, 20480, 4096], ['t', 150001], ['w', 'f', 3, 170000, 50]]
m = I.Model(ops)
json.dump({'f': {'kind': 'model', 'ops': ops, 'gen': 3, 'tag': 'f', 'sum': m.sum()}, 'gone': {'kind': 'absent'}}, open(sys.argv[2] + '/s/manifest.json', 'w'))
right = m.get(0, m.size)
base = I.Model(ops[:1]).get(0, 65536)
moved = right[20480:24576] + base[4096:24576] + right[24576:]
for name, d in (('right', right), ('moved', moved), ('byte', right[:99999] + b'!' + right[100000:]), ('short', right[:-1]), ('long', right + b'x')):
    open(sys.argv[2] + '/' + name, 'wb').write(d)
P
  chk() { "$py" -B "$HERE/lib/integrity.py" check "$W/d" "$W/s" ext4 test > "$W/out" 2>&1; }
  cp "$W/right" "$W/d/f"; chk; r=$?; [ $r -eq 0 ] || cat "$W/out"; ok $r "$py: a file as written is right"
  for f in moved byte short long; do
    cp "$W/$f" "$W/d/f"; chk; [ $? -eq 1 ] && grep -q '^DIFF f: ' "$W/out"; ok $? "$py: a file that is not ($f) is wrong"
  done
  cp "$W/moved" "$W/d/f"; chk; grep -q '^DIFF f: from .* want f write 1 for offset 15; have f write 2 for offset 20495 (-20480)$' "$W/out"
  ok $? "$py: a write that landed 20480 bytes early is named, with where it was meant for ($(grep '^DIFF' "$W/out" | head -n 1))"
  cp "$W/right" "$W/d/f"; : > "$W/d/gone"; chk; [ $? -eq 1 ]; ok $? "$py: a deleted name that is back is wrong"
  rm "$W/d/gone"; "$py" -B "$HERE/lib/integrity.py" fill "$W/d" "$W/s" ext4 > "$W/out" 2>&1; [ $? -eq 2 ]
  ok $? "$py: it writes nothing where the volume is not its own"
done

T=$HERE/data-integrity.sh WF=$ROOT/.github/workflows/on-mavericks.yml
runs=$(sed -n 's/.*set -- \(ext4 [a-z0-9 ]*\); else set -- \([a-z0-9 ]*\); fi$/\1|\2/p' "$T"); cli=" ${runs%%|*} " da=" ${runs#*|} "
[ -n "$runs" ]; ok $? "data-integrity.sh's default filesystems: cli$cli; da and login$da"
for b in $(sed -n 's/^ours_type() { case $1 in \([a-z0-9_|]*\)) .*/\1/p' "$ROOT/cli/linuxfs" | tr '|' ' '); do
  fs=${b#macfuse_}
  case $cli in *" $fs "*) case $da in *" $fs "*) r=0 ;; *) r=1 ;; esac ;; *) r=1 ;; esac
  ok $r "$fs, which has a bundle (cli/linuxfs ours_type), is tested by every path"
done
for fs in exfat vfat; do case $cli in *" $fs "*) r=0 ;; *) r=1 ;; esac; ok $r "$fs, an image mount only, is tested by the CLI's"; done
job=$(awk '/^  on-mavericks-integrity:/ { p = 1; next } /^  [a-z]/ { p = 0 } p' "$WF")
printf '%s\n' "$job" | grep -q '^        path: \[cli, da, login\]$'; ok $? "the CI job runs every mount path: cli, da, login"
printf '%s\n' "$job" | grep -q 'sh tests/data-integrity.sh --path "$INTEGRITY_PATH"'; ok $? "and runs data-integrity.sh for it"
for fs in $cli; do grep '^          for fs in ext4 .*gzip -c' "$WF" | grep -q " $fs[ ;]"; ok $? "the images job makes $fs.img.gz for it"; done
echo "1..$n"
exit $bad
