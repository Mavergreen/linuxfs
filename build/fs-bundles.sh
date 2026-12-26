#!/bin/sh
# platform: host-agnostic
# spec: tests/package-test.sh -- the six filesystem bundles DiskArbitration runs on 10.9 (shape proven on 10.9 by an earlier experiment)
#   usage: fs-bundles.sh --version V --out DIR [--with-formatters]
#          Writes DIR/macfuse_<fs>.fs/Contents/Info.plist for ext4, ntfs, btrfs, xfs, f2fs and apfs (0644, DIR's
#          bundles replaced): CFBundleName macfuse_<fs>, probe by macfuse_<fs>.util, mount by mount_macfuse_<fs>,
#          FSSubType 7.. in table order, personality and FSName as the table below (tools/fsrules.c's, which
#          package-test.sh checks it against). A fstypename over 6 characters (the kernel's limit) exits 2.
#          LINUXFS_TEST_EXTRA_FSTYPENAME=NAME adds one row for the test only. Emit format metadata
#          only when staging their formatters, and with them First Aid's keys (Verify -n and Repair -y, both by fsck_macfuse_<fs>)
#          for every one with a checker: all but XFS. Contents/Resources is populated by build/stage.sh.
set -eu
usage() { echo "usage: fs-bundles.sh --version V --out DIR [--with-formatters]" >&2; exit 2; }
V=; out=; formats=no
while [ $# -gt 0 ]; do
  case "$1" in
    --version) [ $# -ge 2 ] || usage; V=$2; shift 2 ;;
    --out) [ $# -ge 2 ] || usage; out=$2; shift 2 ;;
    --with-formatters) formats=yes; shift ;;
    *) usage ;;
  esac
done
[ -n "$V" ] && [ -n "$out" ] || usage
LINUX_GUID=0FC63DAF-8483-4772-8E79-3D69D8477DE4
BASIC_GUID=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7
APFS_GUID=7C3457EF-0000-11AA-AA11-00306543ECAC
# platform: MEASURED on 10.9.5 (Mavericks run 50494595041): FSFormatContentMask Linux makes an APM partition
#           Apple_UNIX_SVR2 (Linux's own APM type), and DiskArbitration probed no bundle for it until listed here
APM_LINUX=Apple_UNIX_SVR2

# platform: DiskArbitration probes a bundle for each FSMediaTypes entry: Partitionless is the whole-disk, no-map
#           case, the rest are content hints (media_type NAME writes one)
media_type() {
  printf '\t\t<key>%s</key>\n\t\t<dict>\n\t\t\t<key>FSMediaProperties</key>\n\t\t\t<dict>\n' "$1"
  if [ "$1" = Partitionless ]; then printf '\t\t\t\t<key>Leaf</key>\n\t\t\t\t<true/>\n\t\t\t\t<key>Whole</key>\n\t\t\t\t<true/>\n'
  else printf '\t\t\t\t<key>Content Hint</key>\n\t\t\t\t<string>%s</string>\n\t\t\t\t<key>Leaf</key>\n\t\t\t\t<true/>\n' "$1"; fi
  printf '\t\t\t</dict>\n\t\t\t<key>FSProbeArguments</key>\n\t\t\t<string>-p</string>\n\t\t\t<key>FSProbeExecutable</key>\n'
  printf '\t\t\t<string>macfuse_%s.util</string>\n\t\t\t<key>FSProbeOrder</key>\n\t\t\t<integer>900</integer>\n\t\t</dict>\n' "$fs"
}

# spec: tools/fsrules.c -- the table: fs, personality, FSName, media types (the bundle is macfuse_<fs>, its fstypename <fs>; FSSubType counts from 7)
TABLE="ext4|ext4|Linux ext4 (linuxfs)|$LINUX_GUID $BASIC_GUID Linux $APM_LINUX Partitionless
ntfs|NTFS-linuxfs|Windows NTFS (linuxfs)|$BASIC_GUID Windows_NTFS Partitionless
btrfs|btrfs|Linux btrfs (linuxfs)|$LINUX_GUID $BASIC_GUID Linux $APM_LINUX Partitionless
xfs|XFS|Linux XFS (linuxfs)|$LINUX_GUID $BASIC_GUID Linux $APM_LINUX Partitionless
f2fs|F2FS|Linux F2FS (linuxfs)|$LINUX_GUID $BASIC_GUID Linux $APM_LINUX Partitionless
apfs|APFS|APFS (linuxfs)|$APFS_GUID Partitionless"
[ -z "${LINUXFS_TEST_EXTRA_FSTYPENAME:-}" ] || TABLE="$TABLE
$LINUXFS_TEST_EXTRA_FSTYPENAME|$LINUXFS_TEST_EXTRA_FSTYPENAME|Linux $LINUXFS_TEST_EXTRA_FSTYPENAME (linuxfs)|$LINUX_GUID $BASIC_GUID Linux $APM_LINUX Partitionless"
printf '%s\n' "$TABLE" | while IFS='|' read -r fs pers label types; do
  [ ${#fs} -le 6 ] || { echo "fs-bundles.sh: fstypename $fs is over 6 characters" >&2; exit 2; }
done || exit 2
mkdir -p "$out"
sub=7
while IFS='|' read -r fs pers label types; do
  d="$out/macfuse_$fs.fs/Contents"
  rm -rf "$out/macfuse_$fs.fs"
  mkdir -p "$d"
  {
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0">\n<dict>\n'
    printf '\t<key>CFBundleIdentifier</key>\n\t<string>dev.mavergreen.linuxfs.%s</string>\n' "$fs"
    printf '\t<key>CFBundleName</key>\n\t<string>macfuse_%s</string>\n' "$fs"
    printf '\t<key>CFBundlePackageType</key>\n\t<string>fs  </string>\n'
    printf '\t<key>CFBundleShortVersionString</key>\n\t<string>%s</string>\n\t<key>CFBundleVersion</key>\n\t<string>%s</string>\n' "$V" "$V"
    printf '\t<key>FSMediaTypes</key>\n\t<dict>\n'
    for t in $(printf '%s\n' $types | sort); do media_type "$t"; done
    printf '\t</dict>\n\t<key>FSPersonalities</key>\n\t<dict>\n\t\t<key>%s</key>\n\t\t<dict>\n' "$pers"
    printf '\t\t\t<key>FSMountArguments</key>\n\t\t\t<string></string>\n\t\t\t<key>FSMountExecutable</key>\n\t\t\t<string>mount_macfuse_%s</string>\n' "$fs"
    printf '\t\t\t<key>FSName</key>\n\t\t\t<string>%s</string>\n\t\t\t<key>FSSubType</key>\n\t\t\t<integer>%s</integer>\n' "$label" "$sub"
    mask=
    min_size=16777216
    max_size=17592186044416
    if [ "$formats" = yes ]; then
      case "$fs" in
        ext4) mask=Linux ;;
        ntfs) mask=Windows_NTFS ;;
        apfs) mask=$APFS_GUID; min_size=268394496 ;;
        btrfs) mask=Linux; min_size=268394496 ;;
        f2fs) mask=Linux; min_size=134217728 ;;
        xfs) mask=Linux; min_size=314572800 ;;
      esac
    fi
    if [ -n "$mask" ]; then
      printf '\t\t\t<key>FSFormatExecutable</key>\n\t\t\t<string>newfs_linuxfs_%s</string>\n' "$fs"
      printf '\t\t\t<key>FSFormatArguments</key>\n\t\t\t<string></string>\n'
      printf '\t\t\t<key>FSFormatContentMask</key>\n\t\t\t<string>%s</string>\n' "$mask"
      printf '\t\t\t<key>FSFormatMinimumSize</key>\n\t\t\t<integer>%s</integer>\n' "$min_size"
      printf '\t\t\t<key>FSFormatMaximumSize</key>\n\t\t\t<integer>%s</integer>\n' "$max_size"
    fi
    # spec: docs/DETAILS.md "First Aid" -- XFS has a formatter and no checker
    if [ -n "$mask" ] && [ "$fs" != xfs ]; then
      # spec: tools/fs.c fsck -- First Aid: DiskManagement runs FSVerificationExecutable with FSVerificationArguments and the
      #       device, FSRepairExecutable likewise (the keys Apple's hfs.fs and msdos.fs carry on 10.9)
      printf '\t\t\t<key>FSRepairArguments</key>\n\t\t\t<string>-y</string>\n'
      printf '\t\t\t<key>FSRepairExecutable</key>\n\t\t\t<string>fsck_macfuse_%s</string>\n' "$fs"
      printf '\t\t\t<key>FSVerificationArguments</key>\n\t\t\t<string>-n</string>\n'
      printf '\t\t\t<key>FSVerificationExecutable</key>\n\t\t\t<string>fsck_macfuse_%s</string>\n' "$fs"
    fi
    printf '\t\t</dict>\n\t</dict>\n</dict>\n</plist>\n'
  } > "$d/Info.plist"
  chmod 644 "$d/Info.plist"
  sub=$((sub + 1))
done <<EOF
$TABLE
EOF
