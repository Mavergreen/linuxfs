#!/bin/sh
# platform: host-agnostic
#   usage: stage.sh --built DIR --out STAGE [--version V]
#          Lays out linuxfs's install tree under STAGE (replaced): DIR/lklfuse as libexec/lklfuse, the CLI, prober and
#          linuxfs-open when DIR has them, DIR/linuxfs-helper as /Library/PrivilegedHelperTools/dev.mavergreen.linuxfs.helper
#          with its LaunchDaemon, DIR/linuxfs-mountd as /Library/PrivilegedHelperTools/dev.mavergreen.linuxfs.mountd with its
#          LaunchDaemon, DIR/linuxfs-agent with its LaunchAgent, and packaging/pre-uninstall as libexec/mavergreen/pre-uninstall, all under
#          LINUXFS_PREFIX (build/lib.sh), files 0644 and programs 0755. When DIR has linuxfs-fs it also lays out the six DiskArbitration
#          bundles, version V, under System/Library/Filesystems (linuxfs-fs copied to each bundle's macfuse_<fs>.util, mount_macfuse_<fs>
#          and fsck_macfuse_<fs>; with the formatters, each bundle's formatter and First Aid checker (XFS has none) beside them), and Library/PrivilegedHelperTools/dev.mavergreen.linuxfs.d with copies of lklfuse, the CLI, the prober
#          and linuxfs-open for the before-login root path; --version V is then required (exit 2 without it). DIR's linuxfs-volicon goes
#          in the .d directory too, with art/tux.png and its copyright notice (art/README, as tux.README): the postinstall, as root, makes each bundle's volume icon with them. Ownership (0/0)
#          is the packager's.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "$HERE/.." && pwd)}"
export REPO_ROOT
. "$REPO_ROOT/build/lib.sh"
usage() { echo "usage: stage.sh --built DIR --out STAGE [--version V]" >&2; exit 2; }
built=; out=; ver=
while [ $# -gt 0 ]; do
  case "$1" in
    --built) [ $# -ge 2 ] || usage; built=$2; shift 2 ;;
    --out) [ $# -ge 2 ] || usage; out=$2; shift 2 ;;
    --version) [ $# -ge 2 ] || usage; ver=$2; shift 2 ;;
    *) usage ;;
  esac
done
[ -n "$built" ] && [ -n "$out" ] || usage
[ ! -f "$built/linuxfs-fs" ] || [ -n "$ver" ] || usage
[ -f "$built/lklfuse" ] || { echo "stage.sh: no lklfuse in $built" >&2; exit 1; }
formatter_inputs='mke2fs mkntfs mkfs.f2fs mke2fs.conf e2fsprogs-COPYING ntfs-3g-COPYING ntfs-3g-COPYING.LIB f2fs-tools-COPYING mkfs.btrfs btrfs-progs-COPYING mkapfs apfsprogs-COPYING mkfs.xfs xfsprogs-COPYING xfsprogs-COPYING.LIB e2fsck ntfsfix fsck.f2fs btrfs apfsck'
formats=
for p in $formatter_inputs; do [ ! -f "$built/$p" ] || formats=--with-formatters; done
if [ -n "$formats" ]; then
  [ -f "$built/linuxfs-fs" ] || { echo 'stage.sh: formatters need linuxfs-fs bundles' >&2; exit 1; }
  for p in $formatter_inputs; do
    [ -f "$built/$p" ] || { echo "stage.sh: incomplete formatter build (missing $p)" >&2; exit 1; }
  done
  [ -f "$built/LinuxFSDiskUtility.bundle/Contents/Info.plist" ] && \
    [ -f "$built/LinuxFSDiskUtility.bundle/Contents/MacOS/LinuxFSDiskUtility" ] ||
    { echo 'stage.sh: incomplete formatter build (missing LinuxFSDiskUtility.bundle)' >&2; exit 1; }
fi
rm -rf "$out"
t="$out$LINUXFS_PREFIX"
mkdir -p "$t/libexec/mavergreen" "$t/bin"
put() { cp "$1" "$2" && chmod "$3" "$2"; }
put "$built/lklfuse" "$t/libexec/lklfuse" 755
for p in linuxfs-probe linuxfs-open; do [ ! -f "$built/$p" ] || put "$built/$p" "$t/libexec/$p" 755; done
[ ! -f "$REPO_ROOT/cli/linuxfs" ] || put "$REPO_ROOT/cli/linuxfs" "$t/bin/linuxfs" 755
put "$REPO_ROOT/packaging/pre-uninstall" "$t/libexec/mavergreen/pre-uninstall" 755
# spec: INGREDIENTS.md "Conformance deviations" install-path -- root-run code goes where the OS keeps it, not under /usr/local
if [ -f "$built/linuxfs-helper" ]; then
  mkdir -p "$out/Library/PrivilegedHelperTools" "$out/Library/LaunchDaemons"
  put "$built/linuxfs-helper" "$out/Library/PrivilegedHelperTools/dev.mavergreen.linuxfs.helper" 755
  put "$REPO_ROOT/packaging/dev.mavergreen.linuxfs.helper.plist" "$out/Library/LaunchDaemons/dev.mavergreen.linuxfs.helper.plist" 644
fi
# spec: packaging/dev.mavergreen.linuxfs.mountd.plist -- the mount daemon, root's like the helper; launchd starts it when its socket is used
if [ -f "$built/linuxfs-mountd" ]; then
  mkdir -p "$out/Library/PrivilegedHelperTools" "$out/Library/LaunchDaemons"
  put "$built/linuxfs-mountd" "$out/Library/PrivilegedHelperTools/dev.mavergreen.linuxfs.mountd" 755
  put "$REPO_ROOT/packaging/dev.mavergreen.linuxfs.mountd.plist" "$out/Library/LaunchDaemons/dev.mavergreen.linuxfs.mountd.plist" 644
fi
if [ -f "$built/linuxfs-agent" ]; then
  put "$built/linuxfs-agent" "$t/libexec/linuxfs-agent" 755
  mkdir -p "$out/Library/LaunchAgents"
  put "$REPO_ROOT/packaging/dev.mavergreen.linuxfs.agent.plist" "$out/Library/LaunchAgents/dev.mavergreen.linuxfs.agent.plist" 644
fi
# spec: tests/package-test.sh -- DiskArbitration's bundles: one linuxfs-fs binary, copied to each role name (it picks its role
#       from argv[0], tools/fsrules.c). Root runs them, so they are in /System/Library/Filesystems, root:wheel (the packager's).
if [ -f "$built/linuxfs-fs" ]; then
  sh "$REPO_ROOT/build/fs-bundles.sh" --version "$ver" --out "$out/System/Library/Filesystems" ${formats:+"$formats"}
  for fs in ext4 ntfs btrfs xfs f2fs apfs; do
    r="$out/System/Library/Filesystems/macfuse_$fs.fs/Contents/Resources"
    mkdir -p "$r"
    for n in "macfuse_$fs.util" "mount_macfuse_$fs" "fsck_macfuse_$fs"; do put "$built/linuxfs-fs" "$r/$n" 755; done
    if [ -n "$formats" ]; then
      case "$fs" in
        ext4)
          put "$REPO_ROOT/packaging/newfs-linuxfs" "$r/newfs_linuxfs_ext4" 755
          put "$built/mke2fs" "$r/mke2fs" 755
          put "$built/e2fsck" "$r/e2fsck" 755
          put "$built/mke2fs.conf" "$r/mke2fs.conf" 644
          put "$built/e2fsprogs-COPYING" "$r/e2fsprogs-COPYING" 644 ;;
        ntfs)
          put "$REPO_ROOT/packaging/newfs-linuxfs" "$r/newfs_linuxfs_ntfs" 755
          put "$built/mkntfs" "$r/mkntfs" 755
          put "$built/ntfsfix" "$r/ntfsfix" 755
          for n in ntfs-3g-COPYING ntfs-3g-COPYING.LIB; do put "$built/$n" "$r/$n" 644; done ;;
        apfs)
          put "$REPO_ROOT/packaging/newfs-linuxfs" "$r/newfs_linuxfs_apfs" 755
          put "$built/mkapfs" "$r/mkapfs" 755
          put "$built/apfsck" "$r/apfsck" 755
          put "$built/apfsprogs-COPYING" "$r/apfsprogs-COPYING" 644 ;;
        btrfs)
          put "$REPO_ROOT/packaging/newfs-linuxfs" "$r/newfs_linuxfs_btrfs" 755
          put "$built/mkfs.btrfs" "$r/mkfs.btrfs" 755
          put "$built/btrfs" "$r/btrfs" 755
          put "$built/btrfs-progs-COPYING" "$r/btrfs-progs-COPYING" 644 ;;
        f2fs)
          put "$REPO_ROOT/packaging/newfs-linuxfs" "$r/newfs_linuxfs_f2fs" 755
          put "$built/mkfs.f2fs" "$r/mkfs.f2fs" 755
          put "$built/fsck.f2fs" "$r/fsck.f2fs" 755
          put "$built/f2fs-tools-COPYING" "$r/f2fs-tools-COPYING" 644 ;;
        xfs)
          put "$REPO_ROOT/packaging/newfs-linuxfs" "$r/newfs_linuxfs_xfs" 755
          put "$built/mkfs.xfs" "$r/mkfs.xfs" 755
          for n in xfsprogs-COPYING xfsprogs-COPYING.LIB; do put "$built/$n" "$r/$n" 644; done ;;
      esac
    fi
  done
fi
# spec: tools/fs.c mount_as_root -- the before-login root path execs these (names and directory as it spells them), as _linuxfs
pd="$out/Library/PrivilegedHelperTools/dev.mavergreen.linuxfs.d"
mkdir -p "$pd"
put "$built/lklfuse" "$pd/lklfuse" 755
[ ! -f "$REPO_ROOT/cli/linuxfs" ] || put "$REPO_ROOT/cli/linuxfs" "$pd/linuxfs" 755
for p in linuxfs-probe linuxfs-open; do [ ! -f "$built/$p" ] || put "$built/$p" "$pd/$p" 755; done
# spec: packaging/postinstall-hook -- root runs linuxfs-volicon at install, so it and the Tux it reads are where root's code is
if [ -f "$built/linuxfs-volicon" ]; then
  put "$built/linuxfs-volicon" "$pd/linuxfs-volicon" 755
  put "$REPO_ROOT/art/tux.png" "$pd/tux.png" 644
  # spec: art/README -- Tux's copyright notice, which its terms say must go with it (Simon Budig's README, in art/README)
  put "$REPO_ROOT/art/README" "$pd/tux.README" 644
fi
# spec: tools/mip-diskutility -- optional MIP bundle for Disk Utility volume naming (loaded only when MIP is installed)
if [ -d "$built/LinuxFSDiskUtility.bundle" ]; then
  mb="$built/LinuxFSDiskUtility.bundle/Contents"
  [ -f "$mb/Info.plist" ] && [ -f "$mb/MacOS/LinuxFSDiskUtility" ] ||
    { echo 'stage.sh: incomplete LinuxFSDiskUtility.bundle' >&2; exit 1; }
  md="$out/usr/share/mip/Bundles/LinuxFSDiskUtility.bundle/Contents"
  mkdir -p "$md/MacOS"
  put "$mb/Info.plist" "$md/Info.plist" 644
  put "$mb/MacOS/LinuxFSDiskUtility" "$md/MacOS/LinuxFSDiskUtility" 755
fi
rmdir "$t/bin" 2>/dev/null || :
find "$out" -type d -exec chmod 755 {} +
