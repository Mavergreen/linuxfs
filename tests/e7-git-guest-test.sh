#!/bin/sh
# platform: host-agnostic -- stubbed guest admission, six mounts and detached evidence
set -u
HERE=$(cd "$(dirname "$0")" && pwd) || exit 1
T=$(mktemp -d "${TMPDIR:-/tmp}/e7-guest-test.XXXXXX") || exit 1
cleanup() {
  for log in "$T"/*.log; do
    [ -f "$log" ] || continue
    retained=$(sed -n 's/^# E7 raw images and logs retained at //p' "$log" | tail -n 1)
    case $retained in /private/tmp/e7-git-guest.*) [ ! -d "$retained" ] || rm -rf "$retained" ;; esac
  done
  rm -rf "$T"
}
trap cleanup EXIT INT TERM
mkdir -p "$T/bin" "$T/prefix/bin" "$T/runner/lib" "$T/in" "$T/state" "$T/mnt" || exit 1
cp "$HERE/e7-git-guest.sh" "$T/runner/" 2>/dev/null || :
cp "$HERE/lib/e7-git.sh" "$T/runner/lib/" || exit 1
for fs in ext4 ntfs btrfs xfs f2fs apfs; do printf '%s\n' "$fs" > "$T/in/$fs.img"; done
cat > "$T/runner/e7-git-darwin.sh" <<'SH'
#!/bin/sh
mkdir -p "$1/e7-git.STUB" "$2/e7-git.STUB" || exit 1
echo '# HFS evidence: '"$1/e7-git.STUB"
echo '# linuxfs evidence: '"$2/e7-git.STUB"
[ "${E7_STUB_NO_RESULT:-0}" != 1 ] || {
  echo 'ok 1 - git clone, update, gc and fsck match the HFS+ control'; echo '1..1'; exit 0;
}
echo valid > "$1/e7-git.STUB/control.result"
echo valid > "$1/e7-git.STUB/target.result"
if [ "${E7_STUB_EXTRA_NOTOK:-0}" = 1 ]; then echo 'not ok 2 - hidden failure'; fi
if [ "${E7_STUB_PREFIX_NOTOK:-0}" = 1 ]; then echo '# child said not ok 2 - hidden failure'; fi
echo 'ok 1 - git clone, update, gc and fsck match the HFS+ control'; echo '1..1'
SH
cat > "$T/bin/uname" <<'SH'
#!/bin/sh
echo Darwin
SH
cat > "$T/bin/id" <<'SH'
#!/bin/sh
echo 501
SH
cat > "$T/bin/sw_vers" <<'SH'
#!/bin/sh
echo 10.9.5
SH
cat > "$T/bin/git" <<'SH'
#!/bin/sh
[ "${E7_STUB_GIT_FAIL:-0}" != 1 ] || exit 1
echo 'git version stub'
SH
cat > "$T/bin/hdiutil" <<'SH'
#!/bin/sh
case $1 in
  attach) fs=${5##*/}; fs=${fs%.img}; rm -f "$E7_STUB_STATE/detach-called"
          echo "$fs" > "$E7_STUB_STATE/fs"; echo "$5" > "$E7_STUB_STATE/image";
          echo attached > "$E7_STUB_STATE/attached";
          [ "${E7_STUB_ATTACH_AMBIG:-0}" != 1 ] || { echo 'attach completed without a device line'; exit 0; }
          if [ "${E7_STUB_STARTUP:-0}" = 1 ]; then echo '/dev/disk0 Apple_partition_scheme'
          elif [ "${E7_STUB_FORGED_ATTACH:-0}" = 1 ]; then echo '/dev/disk8 Apple_partition_scheme'
          else echo '/dev/disk9 Apple_partition_scheme'; fi ;;
  info) [ "${E7_STUB_INFO_FAIL:-0}" != 1 ] || exit 1
        [ "${E7_STUB_INFO_EMPTY_AFTER:-0}" != 1 ] || [ ! -f "$E7_STUB_STATE/detach-called" ] || exit 0
        echo 'framework       : 373'
        echo 'driver          : 10.9v373'
        if [ -f "$E7_STUB_STATE/attached" ] && [ "${E7_STUB_INFO_MISSING:-0}" != 1 ]; then
          echo "image-path : $(cat "$E7_STUB_STATE/image")"
          if [ "${E7_STUB_STARTUP:-0}" = 1 ]; then echo '/dev/disk0 Apple_partition_scheme'
          elif [ "${E7_STUB_INFO_WRONG_WHILE_MOUNTED:-0}" = 1 ] && [ -f "$E7_STUB_STATE/mounted" ]; then
            echo '/dev/disk8 Apple_partition_scheme'
          else echo '/dev/disk9 Apple_partition_scheme'; fi
        fi ;;
  detach) [ "${E7_STUB_DETACH_FAIL:-0}" != 1 ] || exit 1
          echo "$2" > "$E7_STUB_STATE/detach-target"
          [ "$2" = /dev/disk9 ] || exit 1
          echo called > "$E7_STUB_STATE/detach-called"
          [ "${E7_STUB_DETACH_NOOP:-0}" != 1 ] || exit 0
          rm -f "$E7_STUB_STATE/attached" ;;
  *) exit 1 ;;
esac
SH
E7_REAL_GZIP=$(command -v gzip) || exit 1
export E7_REAL_GZIP
cat > "$T/bin/gzip" <<'SH'
#!/bin/sh
if [ "${E7_STUB_GZIP_WRONG:-0}" = 1 ] && [ "$1" = -1c ]; then
  printf 'different valid bytes\n' | "$E7_REAL_GZIP" -c
else exec "$E7_REAL_GZIP" "$@"; fi
SH
cat > "$T/prefix/bin/linuxfs" <<'SH'
#!/bin/sh
[ "$1" = mount ] && [ "$2" = /dev/disk9 ] || exit 1
echo mounted > "$E7_STUB_STATE/mounted"
echo "$E7_STUB_MOUNT"
SH
cat > "$T/bin/diskutil" <<'SH'
#!/bin/sh
[ "$1" = unmount ] && [ "$2" = /dev/disk9 ] || exit 1
echo "$2" > "$E7_STUB_STATE/unmount-target"
[ "${E7_STUB_UNMOUNT_FAIL:-0}" != 1 ] || exit 1
rm -f "$E7_STUB_STATE/mounted"
SH
cat > "$T/bin/mount" <<'SH'
#!/bin/sh
[ "${E7_STUB_ROOT_MISSING:-0}" = 1 ] || echo '/dev/disk0s2 on / (hfs, local, journaled)'
[ "${E7_STUB_ROOT_DUPLICATE:-0}" != 1 ] || echo '/dev/disk1s2 on / (hfs, local, journaled)'
if [ -f "$E7_STUB_STATE/mounted" ]; then
  fs=$(cat "$E7_STUB_STATE/fs")
  if [ "${E7_STUB_WRONG_SOURCE:-0}" = 1 ]; then d=/dev/disk8; else d=/dev/disk9; fi
  if [ "${E7_STUB_WRONG_TYPE:-0}" = 1 ]; then fs=other; fi
  echo "$d on $E7_STUB_MOUNT (macfuse_$fs, local)"
fi
SH
chmod +x "$T"/bin/* "$T/prefix/bin/linuxfs" "$T/runner/e7-git-darwin.sh" || exit 1
E7_STUB_MOUNT=$(cd "$T/mnt" && pwd -P) || exit 1
export E7_STUB_STATE=$T/state E7_STUB_MOUNT
export LINUXFS_PREFIX=$T/prefix LINUXFS_DISPOSABLE_GUEST=1
PATH=$T/bin:$PATH; export PATH
if sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/good" > "$T/good.log" 2>&1 &&
   [ "$(find "$T/good" -name image.img.gz | wc -l | tr -d ' ')" = 6 ] &&
   [ "$(find "$T/good" -name control.result | wc -l | tr -d ' ')" = 6 ] &&
   [ "$(find "$T/good" -name target.result | wc -l | tr -d ' ')" = 6 ] &&
   [ "$(find "$T/good" -name target.path | wc -l | tr -d ' ')" = 6 ] &&
   [ -f "$T/good/complete" ] && [ ! -f "$T/state/attached" ] && [ ! -f "$T/state/mounted" ]; then
  echo 'ok 1 - six exact mounts archive detached images and results'
else cat "$T/good.log"; for f in "$T/good/ext4"/*.log; do [ ! -f "$f" ] || { echo "# $f"; cat "$f"; }; done; echo 'not ok 1 - complete guest bundle'; exit 1; fi
for fs in ext4 ntfs btrfs xfs f2fs apfs; do
  actual=$(gzip -dc "$T/good/$fs/image.img.gz" | shasum -a 256 | awk '{ print $1 }') || exit 1
  [ "$actual" = "$(cat "$T/good/$fs/post-image.sha256")" ] || { echo "not ok 1 - $fs archive differs from raw image"; exit 1; }
done
if E7_STUB_WRONG_SOURCE=1 sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/wrong-source" > "$T/wrong-source.log" 2>&1; then
  echo 'not ok 2 - wrong source passed'; exit 1
fi
echo 'ok 2 - wrong source refuses'
if E7_STUB_WRONG_TYPE=1 sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/wrong-type" > "$T/wrong-type.log" 2>&1; then
  echo 'not ok 3 - wrong type passed'; exit 1
fi
echo 'ok 3 - wrong product type refuses'
if E7_STUB_NO_RESULT=1 sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/no-result" > "$T/no-result.log" 2>&1; then
  echo 'not ok 4 - missing results passed'; exit 1
fi
echo 'ok 4 - forged scenario success without results refuses'
printf duplicate | gzip -c > "$T/in/ext4.img.gz"
if sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/duplicate" > "$T/duplicate.log" 2>&1; then
  echo 'not ok 5 - ambiguous input passed'; exit 1
fi
echo 'ok 5 - ambiguous image source refuses'
rm "$T/in/ext4.img.gz"
if E7_STUB_UNMOUNT_FAIL=1 E7_GUEST_RETRIES=0 sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/unmount" > "$T/unmount.log" 2>&1; then
  echo 'not ok 6 - failed unmount passed'; exit 1
fi
[ -f "$T/state/attached" ] && [ -f "$T/state/mounted" ] || { echo 'not ok 6 - failed unmount detached or lost mount state'; exit 1; }
echo 'ok 6 - failed unmount retains attached raw image'
rm -f "$T/state/attached" "$T/state/mounted"
if E7_STUB_DETACH_FAIL=1 E7_GUEST_RETRIES=0 sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/detach" > "$T/detach.log" 2>&1; then
  echo 'not ok 7 - failed detach passed'; exit 1
fi
[ -f "$T/state/attached" ] && [ ! -f "$T/state/mounted" ] || { echo 'not ok 7 - failed detach state'; exit 1; }
echo 'ok 7 - failed detach retains raw image and evidence'
rm -f "$T/state/attached"
mv "$T/in/f2fs.img" "$T/f2fs.img"
if sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/missing" > "$T/missing.log" 2>&1; then
  echo 'not ok 8 - missing image passed'; exit 1
fi
echo 'ok 8 - missing source image refuses'
mv "$T/f2fs.img" "$T/in/f2fs.img"
if E7_STUB_EXTRA_NOTOK=1 sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/extra-notok" > "$T/extra-notok.log" 2>&1; then
  echo 'not ok 9 - hidden not-ok line passed'; exit 1
fi
echo 'ok 9 - a hidden not-ok line refuses'
if E7_STUB_STARTUP=1 sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/startup" > "$T/startup.log" 2>&1; then
  echo 'not ok 10 - startup disk source passed'; exit 1
fi
[ -f "$T/state/attached" ] && [ ! -f "$T/state/mounted" ] || { echo 'not ok 10 - startup disk was detached or mounted'; exit 1; }
echo 'ok 10 - startup disk source refuses'
rm -f "$T/state/attached"
if E7_STUB_DETACH_NOOP=1 sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/noop-detach" > "$T/noop-detach.log" 2>&1; then
  echo 'not ok 11 - rc0 no-op detach passed'; exit 1
fi
echo 'ok 11 - rc0 no-op detach refuses'
rm -f "$T/state/attached"
if E7_STUB_GZIP_WRONG=1 sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/wrong-gzip" > "$T/wrong-gzip.log" 2>&1; then
  echo 'not ok 12 - valid wrong gzip passed'; exit 1
fi
echo 'ok 12 - valid wrong gzip refuses'
if E7_STUB_ATTACH_AMBIG=1 sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/info-fallback" > "$T/info-fallback.log" 2>&1 &&
   [ -f "$T/info-fallback/complete" ]; then
  echo 'ok 13 - exact-image info recovers absent attach device line'
else echo 'not ok 13 - exact-image info did not recover attach'; exit 1; fi
if E7_STUB_INFO_MISSING=1 sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/no-info" > "$T/no-info.log" 2>&1; then
  echo 'not ok 14 - unverified attachment passed'; exit 1
fi
echo 'ok 14 - attachment absent from info refuses'
if E7_STUB_PREFIX_NOTOK=1 sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/prefix-notok" > "$T/prefix-notok.log" 2>&1; then
  echo 'not ok 15 - prefixed not-ok line passed'; exit 1
fi
echo 'ok 15 - prefixed not-ok line refuses'
if E7_STUB_GIT_FAIL=1 sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/no-git" > "$T/no-git.log" 2>&1; then
  echo 'not ok 16 - unavailable Git passed'; exit 1
fi
grep -Fq 'Git is absent or cannot run' "$T/no-git.log" || { echo 'not ok 16 - missing Git was not visible'; exit 1; }
[ ! -f "$T/state/attached" ] || { echo 'not ok 16 - Git check reached attachment'; exit 1; }
echo 'ok 16 - unavailable guest Git refuses before attachment'
rm -f "$T/state/detach-called"
if E7_STUB_INFO_EMPTY_AFTER=1 sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/empty-after" > "$T/empty-after.log" 2>&1; then
  echo 'not ok 17 - empty hdiutil info after detach passed'; exit 1
fi
echo 'ok 17 - empty hdiutil info after detach refuses'
rm -f "$T/state/detach-target"
if E7_STUB_FORGED_ATTACH=1 E7_STUB_INFO_MISSING=1 E7_GUEST_RETRIES=0 \
   sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/foreign" > "$T/foreign.log" 2>&1; then
  echo 'not ok 18 - unbound foreign device passed'; exit 1
fi
[ ! -f "$T/state/detach-target" ] && [ -f "$T/state/attached" ] || {
  echo 'not ok 18 - unbound foreign device was detached or targeted'; exit 1;
}
echo 'ok 18 - unbound device is retained for manual inspection, never detached'
rm -f "$T/state/detach-target"
if E7_STUB_ROOT_MISSING=1 sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/no-root" > "$T/no-root.log" 2>&1; then
  echo 'not ok 19 - missing HFS root passed'; exit 1
fi
[ ! -f "$T/state/detach-target" ] && [ -f "$T/state/attached" ] || {
  echo 'not ok 19 - device detached with root identity absent'; exit 1;
}
echo 'ok 19 - missing root identity prevents detach'
rm -f "$T/state/detach-target"
if E7_STUB_ROOT_DUPLICATE=1 sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/duplicate-root" > "$T/duplicate-root.log" 2>&1; then
  echo 'not ok 20 - ambiguous HFS root passed'; exit 1
fi
[ ! -f "$T/state/detach-target" ] && [ -f "$T/state/attached" ] || {
  echo 'not ok 20 - device detached with ambiguous root identity'; exit 1;
}
echo 'ok 20 - ambiguous root identity prevents detach'
rm -f "$T/state/unmount-target"
if E7_STUB_INFO_WRONG_WHILE_MOUNTED=1 sh "$T/runner/e7-git-guest.sh" "$T/in" "$T/reused" > "$T/reused.log" 2>&1; then
  echo 'not ok 21 - changed image/device binding passed'; exit 1
fi
[ ! -f "$T/state/unmount-target" ] && [ -f "$T/state/mounted" ] && [ -f "$T/state/attached" ] || {
  echo 'not ok 21 - reused device was unmounted'; exit 1;
}
echo 'ok 21 - changed binding prevents unmount of a foreign device'
echo '1..21'
