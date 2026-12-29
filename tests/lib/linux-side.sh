#!/bin/sh
# platform: host-agnostic
#   usage: linux-side.sh make NAME DIR    what Linux makes for the macOS suite NAME, in DIR
#          linux-side.sh check NAME DIR   Linux's verdict on what NAME left in DIR: "ok - " and "not ok - " lines
#          linux-side.sh pack DEST        (on Linux) every NAME's files, gzipped, for a Mac with no Linux beside it
#          linux-side.sh later DIR        (on Linux) the verdicts such a Mac put off, all of them
#          On a Mac, make and check go through build/linux-host.sh, unless LINUXFS_LINUX_MADE names a directory pack made: then
#          make takes the files from it, and check keeps DIR's in $LINUXFS_LINUX_LATER, for later. Neither ever does without.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
MADE='fs-test helper-test mountd-test lklfuse-ops-darwin lklfuse-sigterm-darwin'
CHECKED='ntfs-format-512 ntfs-format-4096 xfs-format lklfuse-ops-xattrs'
LINUXDATA=0FC63DAF-8483-4772-8E79-3D69D8477DE4
usage() { sed -n 's/^#   usage: /usage: /p; s/^#          linux-side/       linux-side/p' "$0" >&2; exit 2; }
ext4() { truncate -s "$2" "$1" && mkfs.ext4 -q -F ${3:+-L "$3"} ${4:+-U "$4"} "$1"; }
gpt2() { python3 -I "$ROOT/tests/lib/gpt-wrap.py" ext4.img gpt2.img $LINUXDATA ext4.img $LINUXDATA; }

make() (  # NAME DIR
  cd "$2" || exit 1
  set -e
  case $1 in
  fs-test)
    sh "$ROOT/tests/lib/probe-images.sh" "$2"
    for i in ext4 btrfs; do blkid -s UUID -o value $i.img > $i.uuid; done
    gpt2
    sh "$ROOT/tests/lib/first-aid-images.sh" "$2" ;;
  helper-test)
    ext4 ext4.img 32M helped
    ext4 mydata.img 32M 'my data' 0123abcd-4567-89ef-0123-456789abcdef
    truncate -s 64M ssd.img; truncate -s 256M hdd.img; mkapfs -L Fused -F hdd.img ssd.img > /dev/null ;;
  mountd-test)
    ext4 ext4.img 128M 'my data'
    truncate -s 128M btrfs.img; mkfs.btrfs -q -f -L backup btrfs.img > /dev/null
    gpt2 ;;
  lklfuse-ops-darwin)
    ext4 ops.img 64M
    sh "$ROOT/tests/lib/xattr-images.sh" "$2"
    truncate -s 16M ntfs-xa.img; mkntfs -q -F -Q ntfs-xa.img > /dev/null ;;
  lklfuse-sigterm-darwin) ext4 disk.img 64M ;;
  *) echo "linux-side.sh: nothing to make for $1" >&2; exit 2 ;;
  esac
)

said() { if [ "$1" = 0 ]; then echo "ok - $2"; else echo "not ok - $2"; bad=1; fi; }
check() (  # NAME DIR
  cd "$2" || exit 1
  bad=0
  case $1 in
  ntfs-format-*)
    s=${1#ntfs-format-}-byte\ sectors
    ntfsfix -n ntfs.img > /tmp/fix.$$ 2>&1; said $? "$s: Linux's ntfsfix -n finds it sound ($(tail -n 1 /tmp/fix.$$))"
    l=$(ntfslabel ntfs.img 2>&1); [ "$(printf '%s\n' "$l" | tail -n 1)" = 'Café' ]; said $? "$s: and Linux reads its label ($l)"
    rm -f /tmp/fix.$$ ;;
  xfs-format)
    xfs_repair -n xfs.img > /tmp/repair.$$ 2>&1; said $? "Linux's xfs_repair -n finds it clean ($(tail -n 1 /tmp/repair.$$))"
    l=$(xfs_db -r -c label xfs.img 2>&1); [ "$l" = 'label = "Café ü1234"' ]; said $? "and Linux reads its label ($l)"
    want=V5,NLINK,DIRV2,ATTR,ALIGN,LOGV2,EXTFLG,MOREBITS,ATTR2,LAZYSBCOUNT,PROJID32BIT,CRC,FTYPE,FINOBT,SPARSE_INODES,REFLINK,INOBTCNT,BIGTIME
    v=$(xfs_db -r -c version xfs.img 2>&1); case $v in *"= $want") r=0 ;; *) r=1 ;; esac
    said $r "and the features are Linux 6.1's defaults, no more ($v)"
    rm -f /tmp/repair.$$ ;;
  lklfuse-ops-xattrs) sh "$ROOT/tests/lib/check-xattrs.sh" "$2" || bad=1 ;;
  *) echo "linux-side.sh: nothing to check for $1" >&2; exit 2 ;;
  esac
  exit $bad
)

[ "$#" -ge 1 ] || usage
linux=; [ "$(uname -s)" != Linux ] || linux=1
case $1:$# in
make:3)
  mkdir -p "$3" && d=$(cd "$3" && pwd) || exit 1
  if [ -n "$linux" ]; then make "$2" "$d"
  elif [ -n "${LINUXFS_LINUX_MADE:-}" ]; then
    i=0
    for z in "$LINUXFS_LINUX_MADE/$2"/*.gz; do
      [ -f "$z" ] || break
      f=${z##*/}; gunzip -c "$z" > "$d/${f%.gz}" || exit 1; i=$((i + 1))
    done
    [ $i -gt 0 ] || { echo "linux-side.sh: $LINUXFS_LINUX_MADE has nothing for $2" >&2; exit 1; }
  else sh "$ROOT/build/linux-host.sh" sh "$ROOT/tests/lib/linux-side.sh" make "$2" "$d"; fi ;;
check:3)
  d=$(cd "$3" && pwd) || exit 1
  if [ -n "$linux" ]; then check "$2" "$d"
  elif [ -n "${LINUXFS_LINUX_MADE:-}" ]; then
    k=${LINUXFS_LINUX_LATER:?names no directory for what Linux checks later}/$2
    mkdir -p "$k" || exit 1
    for f in "$d"/*.img; do gzip -c "$f" > "$k/${f##*/}.gz" || exit 1; done
    echo "# kept for Linux to check later: $2"
  else sh "$ROOT/build/linux-host.sh" sh "$ROOT/tests/lib/linux-side.sh" check "$2" "$d"; fi ;;
pack:2)
  t=$(mktemp -d "${TMPDIR:-/tmp}/linux-side.XXXXXX") || exit 1
  trap 'rm -rf "${t:?}"' EXIT
  for name in $MADE; do
    mkdir -p "$t/$name" "$2/$name" && sh "$ROOT/tests/lib/linux-side.sh" make "$name" "$t/$name" || { echo "linux-side.sh: $name's files were not made" >&2; exit 1; }
    for f in "$t/$name"/*; do [ ! -f "$f" ] || gzip -c "$f" > "$2/$name/${f##*/}.gz" || exit 1; done
    rm -rf "${t:?}/$name"
  done ;;
later:2)
  t=$(mktemp -d "${TMPDIR:-/tmp}/linux-side.XXXXXX") || exit 1
  trap 'rm -rf "${t:?}"' EXIT
  bad=0
  for name in $CHECKED; do
    mkdir -p "$t/$name"; i=0
    for z in "$2/$name"/*.gz; do
      [ -f "$z" ] || break
      f=${z##*/}; gunzip -c "$z" > "$t/$name/${f%.gz}" || exit 1; i=$((i + 1))
    done
    if [ $i = 0 ]; then echo "not ok - $name: the Mac left nothing to check"; bad=1; continue; fi
    check "$name" "$t/$name" || bad=1
    rm -rf "${t:?}/$name"
  done
  exit $bad ;;
*) usage ;;
esac
