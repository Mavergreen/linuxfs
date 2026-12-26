#!/bin/sh
# platform: macOS-only -- qualifies linuxfs Erase on real Mac OS X 10.9 (disk images, optional virtual USB, GPT/MBR/APM/partitionless, cross-FS reformat, Disk Utility + MIP, and safety refusals)
# spec: .github/workflows/on-mavericks.yml -- the 10.9 Erase acceptance job (runs alongside on-mavericks, exports formatted partition slices for tests/lib/check-fs.sh in the fsck job)
#   usage: erase-mavericks.sh VERSION OUT
#          VERSION is the run's version (the pkg installed). OUT receives exported gzipped slice images
#          (erase-<scheme>-<fs>.img.gz, erase-reformat-<src>-<fs>.img.gz, and optional erase-usb-*.img.gz),
#          Disk Utility screenshots (*.png), UI dumps (*.log on failure), and system.log delta.
#          Run as the guest's user over ssh, not root; GUI checks go through /usr/local/bin/guest-macosx-aqua.
#          Required: LINUXFS_DISPOSABLE_GUEST=1 (set by on-mavericks.yml on the mavericks-vm guest); without it the script
#          skips (77), so shipyard's run-repo-tests.sh (every top-level tests/*.sh) on a 10.9 developer Mac never runs it.
#          Optional environment variables:
#            LINUXFS_ERASE_USB_DISK     The USB disk to destroy (diskN or /dev/diskN): whole, USB, not the boot disk.
#                                       Unset, only the disk under USB serial MVM-SCRATCH-USB (the mavericks-vm scratch) is
#                                       used; with no serial match the USB matrix is skipped, never guessed at.
#            LINUXFS_ERASE_REQUIRE_USB  If set to 1, fail when no virtual USB disk is found; the chosen disk must be
#                                       600..700 MiB, and with no serial match exactly one such USB disk may stand in
#                                       (tests/lib/usb-detect.sh).
#            LINUXFS_ERASE_REQUIRE_MIP  If set to 1, fail when MIP, Aqua, or Accessibility is unavailable.
#            LINUXFS_FA_IMAGES          A directory of tests/lib/first-aid-images.sh's images, gzipped (fa-<fs>.img.gz,
#                                       fa-<fs>-bad.img.gz): First Aid's checkers are run on them as root.
#          Exits 77 when prerequisites cannot be met (not 10.9, LINUXFS_DISPOSABLE_GUEST unset, wrong args, product not installed).
set -u
exec 3>&1

LOG0=$(wc -l < /var/log/system.log 2> /dev/null | tr -d ' ')
LOGHEAD=$(head -n 1 /var/log/system.log 2> /dev/null)

case "$(sw_vers -productVersion 2>/dev/null)" in 10.9*) ;; *) echo "not Mac OS X 10.9 -- skipping"; exit 77 ;; esac
[ "${LINUXFS_DISPOSABLE_GUEST:-0}" = 1 ] || { echo "erases disk images, Disk Utility state and (with LINUXFS_ERASE_USB_DISK or a serial match) a USB disk: runs only where LINUXFS_DISPOSABLE_GUEST=1 says this Mac is a throwaway guest -- skipping"; exit 77; }
[ $# -eq 2 ] || { echo "usage: erase-mavericks.sh VERSION OUT -- skipping"; exit 77; }
P=/usr/local/mavergreen/linuxfs
[ -f "$P/mavergreen.plist" ] || { echo "Linux Filesystems for Mavericks is not installed -- skipping"; exit 77; }
[ "$(id -u)" != 0 ] || { echo "run this as the guest's user, not root: volumes are mounted by users" >&2; exit 1; }

VERSION=$1
mkdir -p "$2" && OUT=$(cd "$2" && pwd) || exit 1
W=/private/tmp/linuxfs-erase
AQUA=/usr/local/bin/guest-macosx-aqua
SCRATCH_MB=640
SCRATCH=$W/scratch.img
SCRATCH2=$W/scratch-two.img
n=0
bad=0
disk=
disk2=
usb_disk=
root_bsd=
root_whole=
old_ntfs_takeover=
ntfs_takeover_saved=
old_apfs_write=
apfs_write_saved=
du_launched=
du_abort=
finish_ready=

tests_dir=$(cd "$(dirname "$0")" && pwd)
. "$tests_dir/lib/settle.sh"
. "$tests_dir/lib/attach-retry.sh"
. "$tests_dir/lib/usb-detect.sh"

ok() { settle_flush; n=$((n + 1)); echo "ok $n - $1"; }
notok() { settle_flush; n=$((n + 1)); echo "not ok $n - $1"; bad=1; }
check() {
  ck_what=$1
  shift
  ck_log=$W/step-$((n + 1)).log
  if "$@" > "$ck_log" 2>&1; then
    ok "$ck_what"
    return 0
  fi
  notok "$ck_what (log follows)"
  sed 's/^/# /' "$ck_log"
  return 1
}
# spec: tests/erase-mavericks.sh die -- a die inside check runs with stdout in the step log, which an exit never prints: fd 3 is
#       the script's own stdout, so the abort's not ok (and finish's plan) reach the TAP stream
die() {
  notok "$1" >&3
  test -n "${finish_ready:-}" || exit 1
  finish >&3
}

# spec: tests/erase-mavericks.sh bounded_fd3 -- what bounded runs (hdiutil, osascript, open -a, diskutil) gets no fd 3: that is the
#       script's own stdout, kept for die alone, and a long-lived child holding it would hold the TAP stream open
bounded() {
  bd_t=$1
  shift
  "$@" 3>&- &
  bd_p=$!
  bd_i=0
  while kill -0 "$bd_p" 2>/dev/null; do
    bd_i=$((bd_i + 1))
    [ "$bd_i" -le "$bd_t" ] || { kill -9 "$bd_p" 2>/dev/null; echo "hung: $*"; return 124; }
    sleep 0.1
  done
  wait "$bd_p"
}

info() {
  diskutil info "$1" 2> /dev/null | sed -n "s|^ *$2: *||p" | sed 's/ *$//' | head -n 1
}

# spec: tests/lib/attach-retry.sh da_attach_retry -- its caller provides image_disk IMAGE (the whole disk IMAGE is attached as),
#       which the stall retry uses to detach the stalled attach; attach_automount here reaches it
image_disk() {
  bounded 300 hdiutil info 2> /dev/null | awk -v p="$1" '
    /^image-path/ { sub(/^image-path[ \t]*:[ \t]*/, ""); cur = ($0 == p) }
    cur && /^\/dev\/disk[0-9]+[ \t]/ { print $1; exit }
  '
}

crashes() {
  ls "$HOME"/Library/Logs/DiagnosticReports/lklfuse_* /Library/Logs/DiagnosticReports/*.panic 2>/dev/null | wc -l | tr -d ' '
}

syslog_delta() {
  if [ -n "$LOGHEAD" ] && [ "$(head -n 1 /var/log/system.log 2>/dev/null)" = "$LOGHEAD" ]; then
    tail -n +"$(( ${LOG0:-0} + 1 ))" /var/log/system.log 2>/dev/null
  else
    cat /var/log/system.log 2>/dev/null
  fi
}

detach_dev() {
  dd_d=${1#/dev/}
  [ -n "$dd_d" ] || return 0
  bounded 600 hdiutil detach "/dev/$dd_d" > "$W/detach.log" 2>&1 && return 0
  bounded 600 hdiutil detach -force "/dev/$dd_d" >> "$W/detach.log" 2>&1 && return 0
  echo "# detach failed: hdiutil detach and detach -force both failed on /dev/$dd_d; it stays attached:"
  sed 's/^/#   /' "$W/detach.log"
  return 1
}

cleanup_disk() {
  if [ -n "$disk" ]; then
    detach_dev "$disk"
    disk=
  fi
}

cleanup_disk2() {
  if [ -n "$disk2" ]; then
    detach_dev "$disk2"
    disk2=
  fi
}

restore_ntfs_takeover() {
  [ -n "$ntfs_takeover_saved" ] || return 0
  if [ -n "$old_ntfs_takeover" ]; then
    case "$old_ntfs_takeover" in
      1|true|TRUE|YES|yes) defaults write dev.mavergreen.linuxfs NTFSTakeover -bool true > /dev/null 2>&1 ;;
      *) defaults write dev.mavergreen.linuxfs NTFSTakeover -bool false > /dev/null 2>&1 ;;
    esac
  else
    defaults delete dev.mavergreen.linuxfs NTFSTakeover > /dev/null 2>&1
  fi
}

restore_apfs_write() {
  [ -n "$apfs_write_saved" ] || return 0
  if [ -n "$old_apfs_write" ]; then
    case "$old_apfs_write" in
      1|true|TRUE|YES|yes) defaults write dev.mavergreen.linuxfs APFSWrite -bool true > /dev/null 2>&1 ;;
      *) defaults write dev.mavergreen.linuxfs APFSWrite -bool false > /dev/null 2>&1 ;;
    esac
  else
    defaults delete dev.mavergreen.linuxfs APFSWrite > /dev/null 2>&1
  fi
}

quit_disk_utility() {
  [ -n "$du_launched" ] || return 0
  du_launched=
  [ -x "$AQUA" ] || return 0
  bounded 100 "$AQUA" osascript -e 'tell application "Disk Utility" to if it is running then quit' > /dev/null 2>&1 < /dev/null || true
}

finish() {
  trap - INT TERM HUP
  quit_disk_utility
  cleanup_disk
  cleanup_disk2
  restore_ntfs_takeover
  restore_apfs_write
  [ "$(crashes)" = "$CRASH0" ] || {
    notok "no new panic or lklfuse crash report"
    ls -l "$HOME"/Library/Logs/DiagnosticReports /Library/Logs/DiagnosticReports 2>&1 | sed 's/^/# /'
  }
  syslog_delta | grep -v 'unlock-keychain\|kcpassword\|security -i' | tail -n 200000 > "$OUT/system.log"
  ar=$(attach_retries 2> /dev/null) || ar=0
  echo "# attach retries: $ar"
  echo "# refused unmount attempts: $(if [ -f "$W/unmount-retries.txt" ]; then wc -l < "$W/unmount-retries.txt" | tr -d ' '; else echo 0; fi)"
  echo "# OUT: $(ls -l "$OUT" | awk 'NR > 1 { printf "%s (%s) ", $NF, $5 }')"
  echo "1..$n"
  exit "$bad"
}

# spec: tests/erase-mavericks.sh refuse_if_boot_target -- never target disk0, the boot volume, whole boot disk, or any slice carrying /
is_boot_or_disk0() {
  ib_d=${1#/dev/}
  ib_d=${ib_d#r}
  case "$ib_d" in
    ''|disk0|disk0s*) return 0 ;;
  esac
  if [ -n "$root_whole" ]; then
    case "$ib_d" in
      "$root_whole"|"${root_whole}"s*) return 0 ;;
    esac
  fi
  if [ -n "$root_bsd" ] && [ "$ib_d" = "$root_bsd" ]; then
    return 0
  fi
  if mount | awk '$NF == "(/)" || $3 == "/" { print $1 }' | grep -qxE "/dev/${ib_d}(s[0-9]+)?"; then
    return 0
  fi
  return 1
}

refuse_if_boot_target() {
  if is_boot_or_disk0 "$1"; then
    die "SAFETY ABORT: refusing to target boot/system disk $1 (root=$root_bsd whole=$root_whole)"
  fi
}

fs_pers() {
  case "$1" in
    ext4) echo ext4 ;;
    ntfs) echo NTFS-linuxfs ;;
    f2fs) echo F2FS ;;
    xfs) echo XFS ;;
    btrfs) echo btrfs ;;
    apfs) echo APFS ;;
    *) return 1 ;;
  esac
}

fs_cli_label() {
  case "$1" in
    ext4) echo ERASEEXT4 ;;
    ntfs) echo ERASENTFS ;;
    f2fs) echo ERASEF2FS ;;
    xfs) echo ERASEXFS ;;
    btrfs) echo ERASEBTRFS ;;
    apfs) echo ERASEAPFS ;;
    *) return 1 ;;
  esac
}

fs_gui_label() {
  case "$1" in
    ext4) echo 'my backup' ;;
    xfs) echo 'My Backup' ;;   # spec: tools/fsrules.c -- 12 bytes at most
    ntfs|f2fs|btrfs|apfs) echo 'My Backup Drive' ;;
    *) return 1 ;;
  esac
}

fs_whole_label() {
  case "$1" in
    ext4) echo 'my backup' ;;
    xfs) echo 'My Backup' ;;   # spec: tools/fsrules.c -- 12 bytes at most
    ntfs|f2fs|btrfs) echo 'My Backup Drive' ;;
    *) return 1 ;;
  esac
}

fs_menu_name() {
  case "$1" in
    ext4) echo 'Linux ext4 (linuxfs)' ;;
    ntfs) echo 'Windows NTFS (linuxfs)' ;;
    f2fs) echo 'Linux F2FS (linuxfs)' ;;
    xfs) echo 'Linux XFS (linuxfs)' ;;
    btrfs) echo 'Linux btrfs (linuxfs)' ;;
    apfs) echo 'APFS (linuxfs)' ;;
    *) return 1 ;;
  esac
}

fs_supports_rw() {
  case "$1" in
    ext4|ntfs|f2fs|xfs|btrfs|apfs) echo yes ;;   # spec: tools/fsrules.c fsrules_default_prefs -- APFSWrite is on by default
    *) return 1 ;;
  esac
}

fmt_bin() {
  echo "/System/Library/Filesystems/macfuse_$1.fs/Contents/Resources/newfs_linuxfs_$1"
}

attach_nomount() {
  an_img=$1
  out=$(bounded 3000 hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage "$an_img" 2>&1) || {
    echo "$out"
    return 1
  }
  an_d=$(printf '%s\n' "$out" | awk '/^\/dev\/disk[0-9]+[ \t]/ { sub(/^\/dev\//, "", $1); print $1; exit }')
  [ -n "$an_d" ] || { echo "attach_nomount: no whole disk in output: $out"; return 1; }
  refuse_if_boot_target "$an_d"
  disk=$an_d
}

attach_automount() {
  aa_img=$1
  da_attach_retry "$aa_img" || { echo "$out"; return 1; }
  aa_d=$(printf '%s\n' "$out" | awk '/^\/dev\/disk[0-9]+[ \t]/ { sub(/^\/dev\//, "", $1); print $1; exit }')
  [ -n "$aa_d" ] || { echo "attach_automount: no whole disk in output: $out"; return 1; }
  refuse_if_boot_target "$aa_d"
  disk=$aa_d
}

# platform: MEASURED on 10.9.5: diskutil info prints no Leaf line (run 50494595041 and a local 10.9.5 blank disk
#           image); IORegistry's IOMedia "Leaf" property does
media_leaf() {
  ioreg -r -c IOMedia -d 1 -w0 -l 2>/dev/null | awk -v b="${1#/dev/}" '
    /^\+-o / { bsd = ""; leaf = "" }
    /"BSD Name" = / { v = $0; sub(/.*"BSD Name" = "/, "", v); sub(/".*/, "", v); bsd = v }
    /"Leaf" = / { v = $0; sub(/.*"Leaf" = /, "", v); leaf = v }
    /^ *}/ { if (bsd == b) { print leaf; exit } }
  '
}

# platform: MEASURED on 10.9.5 (local, diskutil info disk0 and disk0s2): "   Total Size:   500.3 GB (500277790720 Bytes) (exactly
#           977105060 512-Byte-Units)"; a mounted volume also has "Volume Free Space: ... (N Bytes)", so only Total Size is read
size_bytes_of() {
  sb_d=${1#/dev/}
  diskutil info "/dev/$sb_d" 2>/dev/null | sed -n 's/^ *Total Size: .*(\([0-9][0-9]*\) Bytes).*/\1/p' | head -n 1
}

# spec: tests/erase-mavericks.sh data_part_of -- pick the largest non-metadata slice across GPT, MBR, and APM
data_part_of() {
  dp_disk=${1#/dev/}
  dp_best=
  dp_best_sz=0
  for dp_dev in $(diskutil list "/dev/$dp_disk" 2>/dev/null | awk -v p="${dp_disk}s" '$NF ~ "^" p "[0-9]+$" { print $NF }'); do
    dp_type=$(info "$dp_dev" 'Partition Type')
    case "$dp_type" in
      EFI|Apple_partition_map|Apple_Free|Apple_Driver*|Apple_Patches|'Microsoft Reserved') continue ;;
    esac
    dp_sz=$(size_bytes_of "$dp_dev")
    [ -n "$dp_sz" ] || dp_sz=0
    if [ "$dp_sz" -gt "$dp_best_sz" ]; then
      dp_best=$dp_dev
      dp_best_sz=$dp_sz
    fi
  done
  [ -n "$dp_best" ] || return 1
  echo "$dp_best"
}

part_by_name() {
  pb_disk=${1#/dev/}
  pb_name=$2
  for pb_dev in $(diskutil list "/dev/$pb_disk" 2>/dev/null | awk -v p="${pb_disk}s" '$NF ~ "^" p "[0-9]+$" { print $NF }'); do
    if [ "$(info "$pb_dev" 'Volume Name')" = "$pb_name" ]; then
      echo "$pb_dev"
      return 0
    fi
  done
  return 1
}

da_wait_dev() {
  dw_dev=${1#/dev/}
  dw_max=$2
  dw_i=0
  while :; do
    if [ "$(info "$dw_dev" Mounted)" = Yes ]; then
      mp=$(info "$dw_dev" 'Mount Point')
      if [ -n "$mp" ] && mount | grep -qF "/dev/$dw_dev on $mp ("; then
        return 0
      fi
    fi
    dw_i=$((dw_i + 10))
    [ "$dw_i" -le "$dw_max" ] || {
      echo "$dw_dev did not auto-mount within $((dw_max / 10)) s; diskutil info:"
      diskutil info "/dev/$dw_dev" 2>&1
      return 1
    }
    sleep 1
  done
}

# spec: tests/erase-mavericks.sh unmount_clean -- settle, then diskutil unmount up to 5 times 2 s apart (CI run 50508525605
#       case 53: settle saw /Volumes/ERASEEXT4 quiet yet the one unmount failed); each refusal says who holds MP, from root's
#       lsof, so a busy holder is named rather than outwaited. Every refused attempt is a settle note ("# unmount_clean: ...",
#       shown beside the next check, pass or fail) and a line in W/unmount-retries.txt, counted at the end like attach retries
unmount_clean() {
  uc_dev=${1#/dev/}
  uc_mp=$2
  if [ -n "$uc_mp" ] && mount | grep -qF " on $uc_mp ("; then
    settle "$uc_mp"
    uc_try=1
    until bounded 600 diskutil unmount "$uc_mp"; do
      echo "unmount attempt $uc_try of 5 on $uc_mp failed; holders (sudo -n lsof +f -b):"
      echo "# unmount_clean: attempt $uc_try of 5 to unmount $uc_mp was refused" >> "$(settle_notes_file)"
      echo "$uc_mp $uc_try" >> "$W/unmount-retries.txt"
      bounded 100 sudo -n lsof +f -b -- "$uc_mp" > "$W/unmount-lsof.txt" 2>&1 < /dev/null
      sed 's/^/  /' "$W/unmount-lsof.txt"
      [ "$uc_try" -lt 5 ] || return 1
      mount | grep -qF " on $uc_mp (" || break
      uc_try=$((uc_try + 1))
      sleep 2
    done
  elif [ "$(info "$uc_dev" Mounted)" = Yes ]; then
    bounded 600 diskutil unmount "/dev/$uc_dev" || return 1
  fi
  [ "$(info "$uc_dev" Mounted)" != Yes ] || { echo "$uc_dev is still mounted"; return 1; }
}

verify_mounted_fs() {
  vm_fs=$1
  vm_dev=${2#/dev/}
  vm_mp=$3
  vm_label=$4
  vm_rw=$5
  vm_pers=$(fs_pers "$vm_fs")
  vm_got_pers=$(info "$vm_dev" 'File System Personality')
  vm_got_bun=$(info "$vm_dev" 'Type (Bundle)')
  vm_got_name=$(info "$vm_dev" 'Volume Name')
  vm_mline=$(mount | grep -F "/dev/$vm_dev on $vm_mp (" || true)
  echo "personality='$vm_got_pers' bundle='$vm_got_bun' name='$vm_got_name' mp='$vm_mp' mount='$vm_mline'"
  [ "$vm_got_pers" = "$vm_pers" ] || { echo "personality mismatch: got '$vm_got_pers' want '$vm_pers'"; return 1; }
  [ "$vm_got_bun" = "macfuse_$vm_fs" ] || { echo "bundle mismatch: got '$vm_got_bun' want 'macfuse_$vm_fs'"; return 1; }
  if [ -n "$vm_label" ] && [ "$vm_got_name" != "$vm_label" ]; then
    echo "volume name mismatch: got '$vm_got_name' want '$vm_label'"
    return 1
  fi
  printf '%s\n' "$vm_mline" | grep -qF "(macfuse_$vm_fs, " || { echo "mount table type is not macfuse_$vm_fs"; return 1; }
  if [ "$vm_rw" = yes ] && [ "$(fs_supports_rw "$vm_fs")" = yes ]; then
    vm_token="erase-rw-$vm_fs-$(date +%s)"
    printf '%s\n' "$vm_token" > "$vm_mp/erase-check.txt" || { echo "write failed on $vm_mp"; return 1; }
    [ "$(cat "$vm_mp/erase-check.txt")" = "$vm_token" ] || { echo "readback failed on $vm_mp"; return 1; }
    sync
    unmount_clean "$vm_dev" "$vm_mp" || return 1
    bounded 600 diskutil mount "/dev/$vm_dev" || return 1
    da_wait_dev "$vm_dev" 300 || return 1
    [ "$(cat "$mp/erase-check.txt")" = "$vm_token" ] || { echo "readback after remount failed on $mp"; return 1; }
    vm_mp=$mp
  else
    ls -la "$vm_mp" > /dev/null || { echo "listing failed on $vm_mp"; return 1; }
    if ( echo ro-check > "$vm_mp/.ro-check" ) 2>/dev/null; then
      rm -f "$vm_mp/.ro-check"
      echo "expected $vm_fs mount to be read-only on $vm_mp"
      return 1
    fi
  fi
  mp=$vm_mp
}

export_slice() {
  es_dev=${1#/dev/}
  es_name=$2
  [ "$(info "$es_dev" Mounted)" != Yes ] || { echo "export_slice: $es_dev is still mounted"; return 1; }
  rm -f "$W/dd.rc" "$W/dd.err" "$OUT/$es_name.img.gz.tmp"
  (sudo -n dd if="/dev/r$es_dev" bs=1048576 2>"$W/dd.err"; echo $? > "$W/dd.rc") | gzip -c > "$OUT/$es_name.img.gz.tmp"
  es_gz=$?
  es_dd=1
  [ -s "$W/dd.rc" ] && es_dd=$(cat "$W/dd.rc")
  if [ "$es_dd" -ne 0 ] || [ "$es_gz" -ne 0 ]; then
    rm -f "$OUT/$es_name.img.gz.tmp"
    echo "export failed (dd=$es_dd gzip=$es_gz): $(cat "$W/dd.err" 2>/dev/null)"
    return 1
  fi
  mv "$OUT/$es_name.img.gz.tmp" "$OUT/$es_name.img.gz"
}

run_scheme_case() {
  rs_tag=$1
  rs_target_kind=$2   # image | usb
  rs_scheme=$3
  rs_fs=$4
  rs_target_disk=$5
  rs_rw=${6:-yes}
  rs_pers=$(fs_pers "$rs_fs")
  rs_label=$(fs_cli_label "$rs_fs")
  rs_export="erase-${rs_tag}-${rs_fs}"

  if [ "$rs_target_kind" = image ]; then
    attach_nomount "$SCRATCH" || return 1
    rs_dev=$disk
  else
    refuse_if_boot_target "$rs_target_disk"
    rs_dev=$rs_target_disk
  fi

  rs_rc=0
  if ! bounded 1200 diskutil eraseDisk "$rs_pers" "$rs_label" "$rs_scheme" "/dev/$rs_dev"; then
    rs_rc=1
  elif ! rs_part=$(data_part_of "$rs_dev"); then
    echo "no data partition found on $rs_dev after $rs_scheme $rs_pers"
    diskutil list "/dev/$rs_dev" 2>&1
    rs_rc=1
  elif ! da_wait_dev "$rs_part" 300; then
    rs_rc=1
  elif ! verify_mounted_fs "$rs_fs" "$rs_part" "$mp" "$rs_label" "$rs_rw"; then
    rs_rc=1
  elif ! unmount_clean "$rs_part" "$mp"; then
    rs_rc=1
  elif [ "$rs_rw" = yes ] && ! export_slice "$rs_part" "$rs_export"; then
    rs_rc=1
  fi

  if [ "$rs_target_kind" = image ]; then
    cleanup_disk
  fi
  return "$rs_rc"
}

zero_whole_ends() {
  zw_path=$1
  zw_bytes=$2
  dd if=/dev/zero of="$zw_path" bs=1048576 count=2 conv=notrunc > /dev/null 2>&1 || return 1
  zw_mb=$((zw_bytes / 1048576))
  if [ "$zw_mb" -gt 4 ]; then
    dd if=/dev/zero of="$zw_path" bs=1048576 seek="$((zw_mb - 2))" count=2 conv=notrunc > /dev/null 2>&1 || return 1
  fi
}

run_whole_case() {
  rw_tag=$1
  rw_target_kind=$2   # image | usb
  rw_fs=$3
  rw_target_disk=$4
  rw_label=$(fs_whole_label "$rw_fs")
  rw_fmt=$(fmt_bin "$rw_fs")
  rw_export="erase-${rw_tag}-${rw_fs}"

  if [ "$rw_target_kind" = image ]; then
    cleanup_disk
    zero_whole_ends "$SCRATCH" "$((SCRATCH_MB * 1048576))" || return 1
    attach_nomount "$SCRATCH" || return 1
    rw_dev=$disk
  else
    refuse_if_boot_target "$rw_target_disk"
    rw_dev=$rw_target_disk
    bounded 600 diskutil unmountDisk "/dev/$rw_dev" || return 1
    rw_bytes=$(size_bytes_of "$rw_dev")
    [ -n "$rw_bytes" ] || { echo "cannot query size of $rw_dev"; return 1; }
    sudo -n dd if=/dev/zero of="/dev/r$rw_dev" bs=1048576 count=2 > /dev/null 2>&1 || return 1
    if [ "$rw_bytes" -gt 4194304 ]; then
      if [ $((rw_bytes % 1048576)) -eq 0 ]; then
        rw_bs=1048576
      elif [ $((rw_bytes % 4096)) -eq 0 ]; then
        rw_bs=4096
      elif [ $((rw_bytes % 512)) -eq 0 ]; then
        rw_bs=512
      else
        echo "unexpected non-sector-aligned USB disk size: $rw_bytes"
        return 1
      fi
      rw_count=$((2097152 / rw_bs))
      rw_seek=$(((rw_bytes - 2097152) / rw_bs))
      sudo -n dd if=/dev/zero of="/dev/r$rw_dev" bs="$rw_bs" seek="$rw_seek" count="$rw_count" > /dev/null 2>&1 || return 1
    fi
    # platform: re-write a dummy MBR free map before zeroing so IOKit/DiskArbitration re-tastes a blanked USB whole disk (unverified on 10.9 USB)
    sudo -n diskutil partitionDisk "/dev/$rw_dev" 1 MBR free UNUSED 100% > /dev/null 2>&1 || true
    bounded 600 diskutil unmountDisk "/dev/$rw_dev" > /dev/null 2>&1 || true
    sudo -n dd if=/dev/zero of="/dev/r$rw_dev" bs=1048576 count=2 > /dev/null 2>&1 || return 1
    sleep 1
  fi

  rw_rc=0
  if [ "$(info "$rw_dev" Whole)" != Yes ] || [ "$(media_leaf "$rw_dev")" != Yes ]; then
    echo "expected blanked $rw_dev to be a partitionless leaf whole disk (IOMedia Leaf='$(media_leaf "$rw_dev")')"
    diskutil info "/dev/$rw_dev" 2>&1
    diskutil list "/dev/$rw_dev" 2>&1
    rw_rc=1
  elif ! sudo -n "$rw_fmt" -v "$rw_label" "/dev/r$rw_dev"; then
    echo "$rw_fmt failed on whole disk /dev/r$rw_dev"
    rw_rc=1
  fi

  if [ "$rw_rc" -eq 0 ] && [ "$rw_target_kind" = image ]; then
    cleanup_disk
    if ! attach_automount "$SCRATCH"; then
      rw_rc=1
    else
      rw_dev=$disk
    fi
  elif [ "$rw_rc" -eq 0 ]; then
    sleep 2
    if [ "$(info "$rw_dev" Mounted)" != Yes ]; then
      bounded 600 diskutil mount "/dev/$rw_dev" > /dev/null 2>&1 || true
    fi
  fi

  if [ "$rw_rc" -eq 0 ]; then
    if ! da_wait_dev "$rw_dev" 300; then
      rw_rc=1
    elif ! verify_mounted_fs "$rw_fs" "$rw_dev" "$mp" "$rw_label" yes; then
      rw_rc=1
    elif ! unmount_clean "$rw_dev" "$mp"; then
      rw_rc=1
    elif ! export_slice "$rw_dev" "$rw_export"; then
      rw_rc=1
    fi
  fi

  if [ "$rw_target_kind" = image ]; then
    cleanup_disk
  fi
  return "$rw_rc"
}

run_whole_apfs_refusal() {
  wa_target_kind=$1
  wa_target_disk=$2
  wa_fmt=$(fmt_bin apfs)
  if [ "$wa_target_kind" = image ]; then
    cleanup_disk
    zero_whole_ends "$SCRATCH" "$((SCRATCH_MB * 1048576))" || return 1
    attach_nomount "$SCRATCH" || return 1
    wa_dev=$disk
  else
    refuse_if_boot_target "$wa_target_disk"
    wa_dev=$wa_target_disk
  fi
  wa_rc=0
  sudo -n "$wa_fmt" -v ERASEAPFS "/dev/r$wa_dev" > "$W/apfs-whole.err" 2>&1 || wa_rc=$?
  if [ "$wa_target_kind" = image ]; then
    cleanup_disk
  fi
  echo "newfs_linuxfs_apfs on /dev/r$wa_dev exited $wa_rc: $(cat "$W/apfs-whole.err")"
  [ "$wa_rc" -eq 2 ]
}

run_reformat_case() {
  rf_tag=$1
  rf_target_kind=$2   # image | usb
  rf_src=$3           # hfs | fat32 | btrfs
  rf_fs=$4
  rf_target_disk=$5
  case "$rf_src" in
    hfs) rf_src_fmt=JHFS+ rf_src_name=OldHFS ;;
    fat32) rf_src_fmt=FAT32 rf_src_name=OLDFAT32 ;;
    btrfs) rf_src_fmt=btrfs rf_src_name=OLDBTRFS ;;
    *) return 2 ;;
  esac
  rf_pers=$(fs_pers "$rf_fs")
  rf_label=$(fs_cli_label "$rf_fs")
  rf_export="erase-${rf_tag}-${rf_src}-${rf_fs}"

  if [ "$rf_target_kind" = image ]; then
    attach_nomount "$SCRATCH" || return 1
    rf_dev=$disk
  else
    refuse_if_boot_target "$rf_target_disk"
    rf_dev=$rf_target_disk
  fi

  rf_rc=0
  if ! bounded 1200 diskutil eraseDisk "$rf_src_fmt" "$rf_src_name" GPT "/dev/$rf_dev"; then
    rf_rc=1
  elif ! rf_part=$(data_part_of "$rf_dev"); then
    echo "no source partition found on $rf_dev after $rf_src_fmt"
    rf_rc=1
  elif ! da_wait_dev "$rf_part" 300; then
    rf_rc=1
  else
    rf_old_mp=$mp
    if [ "$rf_src" = btrfs ]; then
      rf_src_bun=$(info "$rf_part" 'Type (Bundle)')
      if [ "$rf_src_bun" != macfuse_btrfs ]; then
        echo "expected source partition $rf_part to mount as macfuse_btrfs, got '$rf_src_bun'"
        rf_rc=1
      fi
    fi
    if [ "$rf_rc" -eq 0 ]; then
      printf 'old-%s-marker\n' "$rf_src" > "$rf_old_mp/old-marker.txt" || rf_rc=1
      yes "old-$rf_src payload data" | head -c 2097152 > "$rf_old_mp/old-data.bin" || rf_rc=1
      sync
    fi
    if [ "$rf_rc" -eq 0 ]; then
      if ! bounded 1200 diskutil eraseVolume "$rf_pers" "$rf_label" "/dev/$rf_part"; then
        rf_rc=1
      elif ! da_wait_dev "$rf_part" 300; then
        rf_rc=1
      elif [ -e "$mp/old-marker.txt" ] || [ -e "$mp/old-data.bin" ]; then
        echo "stale $rf_src files still present on $mp after reformat to $rf_fs:"
        ls -la "$mp" 2>&1
        rf_rc=1
      elif ! verify_mounted_fs "$rf_fs" "$rf_part" "$mp" "$rf_label" yes; then
        rf_rc=1
      elif ! unmount_clean "$rf_part" "$mp"; then
        rf_rc=1
      elif ! export_slice "$rf_part" "$rf_export"; then
        rf_rc=1
      fi
    fi
  fi

  if [ "$rf_target_kind" = image ]; then
    cleanup_disk
  fi
  return "$rf_rc"
}

du_pid_of() {
  pgrep -x 'Disk Utility' 2>/dev/null | head -n 1
}

du_bundle_loaded() {
  dl_pid=$(du_pid_of)
  [ -n "$dl_pid" ] || return 1
  if bounded 200 sudo -n lsof -p "$dl_pid" 2>/dev/null | grep -q 'LinuxFSDiskUtility'; then
    return 0
  fi
  if bounded 200 sudo -n vmmap "$dl_pid" 2>/dev/null | grep -q 'LinuxFSDiskUtility'; then
    return 0
  fi
  return 1
}

du_ui_dump() {
  dd_out=$1
  dd_kind=$2
  bounded 200 "$AQUA" osascript -e 'tell application "System Events" to tell process "Disk Utility" to get entire contents of every window' > "$dd_out" 2>&1 < /dev/null || true
  cat > "$W/du-ax-dump.scpt" <<'OSA' || return 0
-- each element is taken out of the list and its AX attributes are read by name; an attribute the element lacks
-- (-1728, most of them on 10.9.5: run 50513902705) prints empty, any other error prints "?" and the error
on attr(e, nm)
  try
    tell application "System Events" to set x to (get value of attribute nm of e)
    if x is missing value then return ""
    return x as text
  on error m number n
    if n is -1728 then return ""
    return "?" & m
  end try
end attr

on run argv
  set lib to load script POSIX file (item 1 of argv)
  tell lib to set wi to mainWin()
  tell application "System Events"
    tell process "Disk Utility"
      set els to (get entire contents of window wi)
    end tell
  end tell
  set out to "main window is window " & wi & linefeed
  repeat with i from 1 to (count of els)
    set e to item i of els
    set r to my attr(e, "AXRole")
    set nm to my attr(e, "AXTitle")
    if nm is "" then
      try
        tell application "System Events" to set nm to (get name of e) as text
      end try
    end if
    set v to my attr(e, "AXValue")
    set d to my attr(e, "AXDescription")
    if (length of v) > 60 then set v to (text 1 thru 60 of v) & "..."
    set out to out & r & " | " & nm & " | " & v & " | " & d & linefeed
  end repeat
  return out
end run
OSA
  [ ! -f "$W/ax-dumped-$dd_kind" ] || return 0
  : > "$W/ax-dumped-$dd_kind"
  bounded 900 "$AQUA" osascript "$W/du-ax-dump.scpt" "$W/du-find.scpt" < /dev/null 2>&1 | tr '\r' '\n' | grep -v '^ *$' | head -n 250 | sed 's/^/# ax: /'
}

# spec: tests/erase-mavericks.sh du_write_scripts -- AX paths MEASURED on 10.9.5 (run 50502412963 du-*-ui.log): the sidebar
#       is outline 1 of scroll area 1 of splitter group 1; an attached image is a row named after its file (scratch.img)
#       with its volumes under it; Erase controls sit in group 1 of tab group 1 (pop up button "Format:", text field
#       "Name:", button "Erase…"); Partition controls in group 1 of group 1 of tab group 1 (pop up buttons "Partition
#       Layout:" and, in group "Partition Information", "Format:"; button "Apply"). Controls are found by role and name
#       anywhere under the tab group, never by index.
# platform: MEASURED on 10.9.5 (runs 50508525605, 50513902705): Disk Utility titles its main window after the selected
#       sidebar item ("OldGUIErase", "OldGUIPart"; "Disk Utility" with nothing selected), so the title is never known
#       ahead (whether a relaunch restores the last selection is UNVERIFIED: the one dump taken before any select, run
#       50513902705 du-erase-apfs-ui.log, showed nothing selected). System Events turns every reference it hands back into one by title (row 8 of ... of window "Disk Utility"),
#       which goes stale (-1728) once a selection renames the window. So the scripts find the main window as the one
#       window holding the sidebar outline (mainWin, never by title), take references fresh right before each use, and
#       after a selection take them again, retrying a stale one (-1728) for a few seconds
du_write_scripts() {
  cat > "$W/du-find.applescript" <<'OSA' || return 1
-- index of the one Disk Utility window that holds the sidebar outline; error 1002 when there is none yet
on mainWin()
  set found to 0
  tell application "System Events"
    tell process "Disk Utility"
      repeat with i from 1 to (count of windows)
        set isMain to false
        try
          if ((value of attribute "AXRole" of window i) as text) is "AXWindow" then
            set isMain to (exists outline 1 of scroll area 1 of splitter group 1 of window i)
          end if
        end try
        if isMain then
          if found is not 0 then error "more than one Disk Utility window holds a sidebar outline"
          set found to i
        end if
      end repeat
    end tell
  end tell
  if found is 0 then error "no Disk Utility window holds the sidebar outline" number 1002
  return found
end mainWin

on rowText(r)
  tell application "System Events"
    try
      return (value of static text 1 of r) as text
    end try
  end tell
  return ""
end rowText

on rowLevel(r)
  tell application "System Events" to return (value of attribute "AXDisclosureLevel" of r) as integer
end rowLevel

-- one fresh snapshot of the sidebar: {window index, row count, index of the one row named volName, index of the disk row
-- above it}. Error 1001 when no row is named volName yet; any other mismatch is a hard error
on locate(volName, diskName)
  set wi to my mainWin()
  tell application "System Events"
    tell process "Disk Utility"
      set rs to rows of outline 1 of scroll area 1 of splitter group 1 of window wi
    end tell
  end tell
  set hit to 0
  repeat with i from 1 to (count of rs)
    if my rowText(item i of rs) is volName then
      if hit is not 0 then error "more than one sidebar row is named " & volName
      set hit to i
    end if
  end repeat
  if hit is 0 then error "no sidebar row is named " & volName number 1001
  set lvl to my rowLevel(item hit of rs)
  set parentIdx to 0
  repeat with j from (hit - 1) to 1 by -1
    if my rowLevel(item j of rs) < lvl then
      set parentIdx to j
      exit repeat
    end if
  end repeat
  if parentIdx is 0 then error "sidebar row " & volName & " has no disk row above it"
  set pt to my rowText(item parentIdx of rs)
  if pt is not diskName then error "sidebar row " & volName & " sits under '" & pt & "', not '" & diskName & "'"
  return {wi, (count of rs), hit, parentIdx}
end locate

-- AXSelected of every sidebar row, read fresh: {index, text} of the one selected row; {0, ""} when none, {-1, ""} when several
on selectedRow()
  set wi to my mainWin()
  set sel to 0
  set selText to ""
  tell application "System Events"
    tell process "Disk Utility"
      set n to count of rows of outline 1 of scroll area 1 of splitter group 1 of window wi
      repeat with i from 1 to n
        if (get value of attribute "AXSelected" of row i of outline 1 of scroll area 1 of splitter group 1 of window wi) is true then
          if sel is not 0 then return {-1, ""}
          set sel to i
          set selText to my rowText(row i of outline 1 of scroll area 1 of splitter group 1 of window wi)
        end if
      end repeat
    end tell
  end tell
  return {sel, selText}
end selectedRow

-- the tab group of the main window, taken fresh
on tabGroup()
  set wi to my mainWin()
  tell application "System Events" to tell process "Disk Utility" to return tab group 1 of splitter group 1 of window wi
end tabGroup

-- entire contents is fetched once with an explicit get and walked by index: "repeat with e in (entire contents of x)"
-- hands out lazy "item 1 of entire contents of ..." references, which System Events cannot resolve (-1700, CI run
-- 50520403384; the same -1700 reproduced on 10.9.5 with "repeat with e in (name of every disk item of f)" in System Events)
on findEl(root, wantRole, wantPrefix, exact)
  tell application "System Events" to set els to (get entire contents of root)
  repeat with i from 1 to (count of els)
    set e to item i of els
    set r to ""
    set nm to ""
    try
      tell application "System Events" to set r to (role of e) as text
    end try
    if r is wantRole then
      try
        tell application "System Events" to set nm to (name of e) as text
      end try
      if exact then
        if nm is wantPrefix then return e
      else
        if nm starts with wantPrefix then return e
      end if
    end if
  end repeat
  error "no " & wantRole & " named '" & wantPrefix & "' under the tab group"
end findEl

-- keystrokes and menus go to whichever app is frontmost: refuse unless Disk Utility is. MEASURED on 10.9.5 (local, screen
-- locked): "set frontmost to true" and "activate" left another app frontmost without an error, and a pop-up pressed
-- there opened no menu ("menu 1 of pop up button" -1719)
on requireFront()
  tell application "System Events"
    tell process "Disk Utility" to set frontmost to true
    repeat 15 times
      if frontmost of process "Disk Utility" then return
      delay 0.2
    end repeat
    set fp to name of first process whose frontmost is true
  end tell
  error "Disk Utility is not frontmost (" & fp & " is); refusing to send keystrokes or open menus"
end requireFront

on chooseMenu(pop, itemName)
  my requireFront()
  tell application "System Events"
    click pop
    set opened to false
    repeat 15 times
      if exists menu 1 of pop then
        set opened to true
        exit repeat
      end if
      delay 0.2
    end repeat
  end tell
  if not opened then
    my requireFront()
    tell application "System Events" to key code 53
    error "pop up button " & my elName(pop) & " opened no menu"
  end if
  tell application "System Events"
    click menu item itemName of menu 1 of pop
    delay 0.5
    set got to (value of pop) as text
  end tell
  if got is not itemName then error "pop up button " & my elName(pop) & " shows '" & got & "', not '" & itemName & "'"
end chooseMenu

on elName(e)
  try
    tell application "System Events" to return (name of e) as text
  end try
  return "?"
end elName

on typeName(tf, newName)
  my requireFront()
  tell application "System Events"
    click tf
    delay 0.1
    set focused of tf to true
    delay 0.1
  end tell
  my requireFront()
  tell application "System Events"
    keystroke "a" using command down
    delay 0.1
    keystroke newName
    delay 0.1
    key code 48
    delay 0.3
    set got to (value of tf) as text
  end tell
  if got is not newName then error "Name field shows '" & got & "', not '" & newName & "'"
end typeName
OSA
  bounded 600 osacompile -o "$W/du-find.scpt" "$W/du-find.applescript" || return 1
  cat > "$W/du-select.scpt" <<'OSA' || return 1
-- argv: volume row name, the disk row it must sit under, "volume" or "disk" (which of the two to select), the library
on run argv
  set volName to item 1 of argv
  set diskName to item 2 of argv
  set pick to item 3 of argv
  set lib to load script POSIX file (item 4 of argv)
  tell application "Disk Utility" to activate
  tell application "System Events" to tell process "Disk Utility" to set frontmost to true
  -- wait for the window and the row: Disk Utility lists a volume a while after it mounts
  set waited to 0
  repeat
    try
      tell lib to set loc to locate(volName, diskName)
      exit repeat
    on error m number n
      if n is not in {1001, 1002, -1728, -1719} then error m number n
      if waited is greater than or equal to 30 then error m & " after " & waited & " s" number n
    end try
    delay 1
    set waited to waited + 1
  end repeat
  if pick is "disk" then
    set tgt to item 4 of loc
  else
    set tgt to item 3 of loc
  end if
  set wi to item 1 of loc
  tell application "System Events"
    tell process "Disk Utility"
      select row tgt of outline 1 of scroll area 1 of splitter group 1 of window wi
    end tell
  end tell
  -- the selection renames the window: prove it afresh, by name, until it holds or 10 s pass
  set lastErr to "the target row never became the one selected row"
  repeat with k from 1 to 10
    delay 1
    try
      tell lib to set loc2 to locate(volName, diskName)
      if pick is "disk" then
        set tgt2 to item 4 of loc2
        set want to diskName
      else
        set tgt2 to item 3 of loc2
        set want to volName
      end if
      tell lib to set selPair to selectedRow()
      set sel to item 1 of selPair
      set selText to item 2 of selPair
      -- proved by text and position: the one selected row reads exactly the wanted name and is the row locate just found
      if selText is want and sel is tgt2 then
        set ttl to "?"
        set wi2 to item 1 of loc2
        try
          tell application "System Events" to tell process "Disk Utility" to set ttl to (get value of attribute "AXTitle" of window wi2) as text
        end try
        return "selected row " & tgt2 & " '" & selText & "' (" & pick & " of " & volName & " under " & diskName & ", window now titled '" & ttl & "') after " & waited & " s"
      end if
      set lastErr to "selected row is " & sel & " '" & selText & "', not " & tgt2 & " '" & want & "'"
      if k is 3 then
        set wi2 to item 1 of loc2
        tell application "System Events" to tell process "Disk Utility" to set value of attribute "AXSelected" of row tgt2 of outline 1 of scroll area 1 of splitter group 1 of window wi2 to true
      end if
    on error m number n
      if n is not in {1001, 1002, -1728, -1719} then error m number n
      set lastErr to m
    end try
  end repeat
  error "sidebar selection not proved: " & lastErr
end run
OSA
  cat > "$W/du-erase-fill.scpt" <<'OSA' || return 1
on run argv
  set lib to load script POSIX file (item 3 of argv)
  set fmtName to item 1 of argv
  set newName to item 2 of argv
  tell application "System Events" to tell process "Disk Utility" to set frontmost to true
  tell lib to set tg to tabGroup()
  tell application "System Events" to click radio button "Erase" of tg
  delay 1
  tell lib to set tg to tabGroup()
  tell lib to chooseMenu(findEl(tg, "AXPopUpButton", "Format:", false), fmtName)
  tell lib to set tg to tabGroup()
  tell lib to typeName(findEl(tg, "AXTextField", "Name:", false), newName)
  return "filled: format '" & fmtName & "' name '" & newName & "'"
end run
OSA
  cat > "$W/du-part-fill.scpt" <<'OSA' || return 1
on run argv
  set lib to load script POSIX file (item 3 of argv)
  set fmtName to item 1 of argv
  set newName to item 2 of argv
  tell application "System Events" to tell process "Disk Utility" to set frontmost to true
  tell lib to set tg to tabGroup()
  tell application "System Events" to click radio button "Partition" of tg
  delay 1
  tell lib to set tg to tabGroup()
  tell lib to chooseMenu(findEl(tg, "AXPopUpButton", "Partition Layout:", false), "1 Partition")
  delay 1
  tell lib to set tg to tabGroup()
  tell lib to chooseMenu(findEl(tg, "AXPopUpButton", "Format:", false), fmtName)
  tell lib to set tg to tabGroup()
  tell lib to typeName(findEl(tg, "AXTextField", "Name:", false), newName)
  return "filled: layout '1 Partition' format '" & fmtName & "' name '" & newName & "'"
end run
OSA
  # spec: tests/erase-mavericks.sh du_confirm -- the sheet must name the scratch volume or image before its destructive button is pressed; otherwise Cancel
  cat > "$W/du-confirm.scpt" <<'OSA' || return 1
on run argv
  set lib to load script POSIX file (item 5 of argv)
  set tabButton to item 1 of argv
  if tabButton is "Erase..." then set tabButton to "Erase" & (character id 8230)
  set sheetButton to item 2 of argv
  set token1 to item 3 of argv
  set token2 to item 4 of argv
  if token1 is "" or token2 is "" then error "empty confirmation token (an empty string is contained in any text)"
  tell application "System Events" to tell process "Disk Utility" to set frontmost to true
  tell lib to set wi to mainWin()
  tell lib to set b to findEl(tabGroup(), "AXButton", tabButton, true)
  tell application "System Events" to click b
  set sh to missing value
  repeat with i from 1 to 50
    try
      tell application "System Events"
        tell process "Disk Utility"
          if exists sheet 1 of window wi then
            set sh to sheet 1 of window wi
          end if
        end tell
      end tell
    end try
    if sh is not missing value then exit repeat
    delay 0.2
  end repeat
  if sh is missing value then error "no confirmation sheet after " & tabButton
  tell application "System Events"
    set txt to ""
    set els to (get entire contents of sh)
    repeat with i from 1 to (count of els)
      set e to item i of els
      try
        if ((role of e) as text) is "AXStaticText" then set txt to txt & " " & ((value of e) as text)
      end try
    end repeat
    if txt does not contain token1 and txt does not contain token2 then
      try
        click button "Cancel" of sh
      end try
      error "confirmation sheet names neither '" & token1 & "' nor '" & token2 & "', cancelled:" & txt
    end if
    click button sheetButton of sh
  end tell
  return "confirmed:" & txt
end run
OSA
  # spec: tests/erase-mavericks.sh wait_du_sheet_done -- "false" only when Disk Utility is gone or its main window shows no sheet; anything unreadable is "unknown", not done
  cat > "$W/du-sheet.scpt" <<'OSA' || return 1
on run argv
  tell application "System Events"
    if not (exists process "Disk Utility") then return "false"
  end tell
  try
    set lib to load script POSIX file (item 1 of argv)
    tell lib to set wi to mainWin()
    tell application "System Events" to tell process "Disk Utility" to return (exists sheet 1 of window wi) as text
  on error m
    return "unknown: " & m
  end try
end run
OSA
}

du_kill() {
  pkill -9 -x 'Disk Utility' > /dev/null 2>&1 || sudo -n pkill -9 -x 'Disk Utility' > /dev/null 2>&1 || true
  dk_i=0
  while pgrep -x 'Disk Utility' > /dev/null 2>&1; do
    dk_i=$((dk_i + 1))
    [ "$dk_i" -le 50 ] || {
      dk_msg="Disk Utility (pid $(pgrep -x 'Disk Utility' | tr '\n' ' ')) is still running 5 s after kill -9; remaining Disk Utility cases skipped"
      echo "# du_kill: $dk_msg"
      echo "not ok: du_kill: $dk_msg" >> "$(settle_notes_file)"
      du_abort=1
      return 1
    }
    sleep 0.1
  done
}

# spec: tests/erase-mavericks.sh du_launch -- each GUI case gets a Disk Utility launched after its scratch disk is ready, with the
#       MIP bundle loaded, and killed before that disk is detached
# platform: MEASURED on 10.9.5 (run 50513902705 system.log 09:38:28): a Disk Utility left running while the scratch image was
#       unmounted and detached threw "-[__NSSetM addObject:]: object cannot be nil" in -[DUBaseDiskListViewController
#       reloadDataNow:]; after it, the reattached image's volume row stayed unnamed for 30 s (case 75)
du_launch() {
  du_launched=1
  bounded 300 "$AQUA" open -a "Disk Utility" > /dev/null 2>&1 < /dev/null || { echo "cannot launch Disk Utility"; return 1; }
  dl_i=0
  until du_bundle_loaded; do
    dl_i=$((dl_i + 1))
    [ "$dl_i" -le 10 ] || { echo "Disk Utility did not load LinuxFSDiskUtility.bundle within 10 s"; return 1; }
    sleep 1
  done
}

# spec: tests/erase-mavericks.sh du_confirm -- a failed confirm may leave a sheet whose default button is destructive: kill Disk Utility, run no more GUI cases
du_confirm() {
  [ -n "$3" ] && [ -n "$4" ] || { echo "du_confirm: empty sheet token"; du_abort=1; du_kill; return 1; }
  bounded 300 "$AQUA" osascript "$W/du-confirm.scpt" "$@" "$W/du-find.scpt" < /dev/null && return 0
  echo "confirm step failed: Disk Utility killed, remaining Disk Utility cases skipped"
  du_abort=1
  du_kill
  return 1
}

# spec: tests/erase-mavericks.sh du_recover -- after any other failed case, let a sheet finish, then kill Disk Utility so nothing carries over
du_recover() {
  wait_du_sheet_done > /dev/null 2>&1 || true
  du_kill
}

du_select_sidebar_row() {
  bounded 600 "$AQUA" osascript "$W/du-select.scpt" "$1" "$2" "$3" "$W/du-find.scpt" < /dev/null
}

du_erase_tab() {
  du_launch || return 1
  du_select_sidebar_row "$1" "$2" volume || return 1
  bounded 300 "$AQUA" osascript "$W/du-erase-fill.scpt" "$3" "$4" "$W/du-find.scpt" < /dev/null || return 1
  bounded 300 "$AQUA" screencapture -x "$5" > /dev/null 2>&1 || true
  du_confirm "Erase..." Erase "$1" "$2"
}

du_partition_tab() {
  du_launch || return 1
  du_select_sidebar_row "$1" "$2" disk || return 1
  bounded 300 "$AQUA" osascript "$W/du-part-fill.scpt" "$3" "$4" "$W/du-find.scpt" < /dev/null || return 1
  bounded 300 "$AQUA" screencapture -x "$5" > /dev/null 2>&1 || true
  du_confirm Apply Partition "$1" "$2"
}

wait_du_sheet_done() {
  wd_i=0
  wd_s=
  while [ "$wd_i" -lt 90 ]; do
    wd_s=$(bounded 100 "$AQUA" osascript "$W/du-sheet.scpt" "$W/du-find.scpt" 2>&1 < /dev/null) || wd_s="unknown: osascript failed: $wd_s"
    [ "$wd_s" = false ] && return 0
    wd_i=$((wd_i + 1))
    sleep 1
  done
  echo "Disk Utility sheet did not finish within 90 s (last: $wd_s)"
  return 1
}

wait_du_result() {
  wr_mode=$1    # part | disk
  wr_target=$2  # slice (diskNsM) or whole disk (diskN)
  wr_fs=$3
  wr_want_name=$4
  wr_max=$5
  wr_want_pers=$(fs_pers "$wr_fs")
  wr_want_bun="macfuse_$wr_fs"
  wr_i=0
  wr_part=
  while :; do
    if [ "$wr_mode" = disk ]; then
      wr_part=$(data_part_of "$wr_target" 2>/dev/null || true)
    else
      wr_part=${wr_target#/dev/}
    fi
    if [ -n "$wr_part" ]; then
      wr_mounted=$(info "$wr_part" Mounted)
      wr_name=$(info "$wr_part" 'Volume Name')
      wr_mp=$(info "$wr_part" 'Mount Point')
      wr_pers=$(info "$wr_part" 'File System Personality')
      wr_bun=$(info "$wr_part" 'Type (Bundle)')
      if [ "$wr_mounted" = Yes ] &&
         [ "$wr_name" = "$wr_want_name" ] &&
         [ "$wr_mp" = "/Volumes/$wr_want_name" ] &&
         [ "$wr_pers" = "$wr_want_pers" ] &&
         [ "$wr_bun" = "$wr_want_bun" ] &&
         mount | grep -qF "/dev/$wr_part on $wr_mp ($wr_want_bun, "; then
        rg_part=$wr_part
        return 0
      fi
    else
      wr_mounted= wr_name= wr_mp= wr_pers= wr_bun=
    fi
    wr_i=$((wr_i + 10))
    if [ "$wr_i" -gt "$wr_max" ]; then
      rg_part=$wr_part
      echo "timed out after $((wr_max / 10)) s waiting for $wr_part: want mounted=Yes name='$wr_want_name' mp='/Volumes/$wr_want_name' personality='$wr_want_pers' bundle='$wr_want_bun'; got mounted='$wr_mounted' name='$wr_name' mp='$wr_mp' personality='$wr_pers' bundle='$wr_bun'"
      return 1
    fi
    sleep 1
  done
}

run_gui_matrix() {
  if [ ! -f /usr/share/mip/loader.dylib ]; then
    if [ "${LINUXFS_ERASE_REQUIRE_MIP:-0}" = 1 ]; then
      notok "Disk Utility + MIP: /usr/share/mip/loader.dylib is missing (LINUXFS_ERASE_REQUIRE_MIP=1)"
    else
      echo "# MIP not installed (/usr/share/mip/loader.dylib absent); skipping Disk Utility GUI naming checks"
    fi
    return 0
  fi
  if [ ! -f /usr/share/mip/Bundles/LinuxFSDiskUtility.bundle/Contents/MacOS/LinuxFSDiskUtility ]; then
    notok "Disk Utility + MIP: LinuxFSDiskUtility.bundle is missing from /usr/share/mip/Bundles"
    return 0
  fi
  if [ ! -x "$AQUA" ]; then
    if [ "${LINUXFS_ERASE_REQUIRE_MIP:-0}" = 1 ]; then
      notok "Disk Utility + MIP: $AQUA is unavailable (LINUXFS_ERASE_REQUIRE_MIP=1)"
    else
      echo "# $AQUA unavailable; skipping Disk Utility GUI naming checks"
    fi
    return 0
  fi

  du_launched=1
  bounded 300 "$AQUA" open -a "Disk Utility" > /dev/null 2>&1 < /dev/null || {
    notok "Disk Utility + MIP: failed to launch Disk Utility"
    return 0
  }
  sleep 3
  if ! du_bundle_loaded; then
    # platform: launchservicesd injection may still be settling right after MIP.pkg postinstall
    quit_disk_utility
    du_launched=1
    sleep 3
    bounded 300 "$AQUA" open -a "Disk Utility" > /dev/null 2>&1 < /dev/null || true
    sleep 3
  fi
  check "Disk Utility + MIP: Disk Utility loaded LinuxFSDiskUtility.bundle" du_bundle_loaded || return 0

  cat > "$W/ax-check.scpt" <<'OSA' || return 1
tell application "Disk Utility" to activate
tell application "System Events"
  if not (UI elements enabled) then error "UI elements enabled is false (assistive access disabled)"
  tell process "Disk Utility" to get name of window 1
end tell
OSA
  if ! bounded 200 "$AQUA" osascript "$W/ax-check.scpt" > "$W/ax.log" 2>&1 < /dev/null; then
    if [ "${LINUXFS_ERASE_REQUIRE_MIP:-0}" = 1 ]; then
      notok "Disk Utility + MIP: System Events accessibility unavailable ($(cat "$W/ax.log"))"
      sudo -n sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" \
        "SELECT client, client_type, allowed, prompt_count FROM access WHERE service = 'kTCCServiceAccessibility'" 2>&1 | sed 's/^/# tcc: /'
      syslog_delta | grep -i 'tccd\|assistive\|accessibility\|System Events' | tail -n 40 | sed 's/^/# syslog: /'
    else
      echo "# System Events accessibility unavailable ($(cat "$W/ax.log")); skipping Disk Utility GUI clicks"
    fi
    return 0
  fi

  du_write_scripts || { notok "Disk Utility + MIP: cannot write the AppleScripts under $W"; return 0; }
  rg_image=${SCRATCH##*/}
  for rg_fs in ext4 ntfs f2fs xfs btrfs apfs; do
    rg_want=$(fs_gui_label "$rg_fs")
    rg_menu=$(fs_menu_name "$rg_fs")
    if [ -n "$du_abort" ]; then
      notok "Disk Utility Erase and Partition tabs ($rg_fs): skipped after an unconfirmed sheet"
      continue
    fi
    du_kill
    if attach_nomount "$SCRATCH" && bounded 1200 diskutil eraseDisk JHFS+ OldGUIErase GPT "/dev/$disk" > "$W/du-prep-$rg_fs.log" 2>&1; then
      rg_part=$(data_part_of "$disk")
      if [ -n "$rg_part" ] && da_wait_dev "$rg_part" 300 > "$W/du-wait-$rg_fs.log" 2>&1; then
        if du_erase_tab OldGUIErase "$rg_image" "$rg_menu" "$rg_want" "$OUT/du-erase-$rg_fs.png" > "$W/du-erase-$rg_fs.log" 2>&1 &&
           wait_du_sheet_done >> "$W/du-erase-$rg_fs.log" 2>&1 &&
           wait_du_result part "$rg_part" "$rg_fs" "$rg_want" 600 >> "$W/du-erase-$rg_fs.log" 2>&1; then
          ok "Disk Utility Erase tab ($rg_fs): exact volume name '$rg_want', personality '$(fs_pers "$rg_fs")', bundle 'macfuse_$rg_fs'"
        else
          notok "Disk Utility Erase tab ($rg_fs): failed for '$rg_want' (got name='$(info "$rg_part" 'Volume Name')' mp='$(info "$rg_part" 'Mount Point')' pers='$(info "$rg_part" 'File System Personality')' bundle='$(info "$rg_part" 'Type (Bundle)')')"
          sed 's/^/# /' "$W/du-erase-$rg_fs.log"
          du_ui_dump "$OUT/du-erase-$rg_fs-ui.log" erase
          bounded 300 "$AQUA" screencapture -x "$OUT/du-erase-$rg_fs-fail.png" > /dev/null 2>&1 || true
          du_recover
        fi
      else
        notok "Disk Utility Erase tab ($rg_fs): could not prepare OldGUIErase"
      fi
    else
      notok "Disk Utility Erase tab ($rg_fs): could not attach/prep scratch disk"
    fi
    du_kill
    cleanup_disk

    if [ -n "$du_abort" ]; then
      notok "Disk Utility Partition tab ($rg_fs): skipped after an unconfirmed sheet"
    elif attach_nomount "$SCRATCH" && bounded 1200 diskutil eraseDisk JHFS+ OldGUIPart GPT "/dev/$disk" > "$W/du-pprep-$rg_fs.log" 2>&1 &&
         rg_old=$(data_part_of "$disk") && [ -n "$rg_old" ] && da_wait_dev "$rg_old" 300 >> "$W/du-pprep-$rg_fs.log" 2>&1; then
      rg_part=
      if du_partition_tab OldGUIPart "$rg_image" "$rg_menu" "$rg_want" "$OUT/du-partition-$rg_fs.png" > "$W/du-part-$rg_fs.log" 2>&1 &&
         wait_du_sheet_done >> "$W/du-part-$rg_fs.log" 2>&1; then
        if wait_du_result disk "$disk" "$rg_fs" "$rg_want" 600 >> "$W/du-part-$rg_fs.log" 2>&1; then
          ok "Disk Utility Partition tab ($rg_fs): exact volume name '$rg_want', personality '$(fs_pers "$rg_fs")', bundle 'macfuse_$rg_fs'"
        else
          notok "Disk Utility Partition tab ($rg_fs): failed for '$rg_want' (got name='$(info "${rg_part:-none}" 'Volume Name')' mp='$(info "${rg_part:-none}" 'Mount Point')' pers='$(info "${rg_part:-none}" 'File System Personality')' bundle='$(info "${rg_part:-none}" 'Type (Bundle)')')"
          sed 's/^/# /' "$W/du-part-$rg_fs.log"
          du_ui_dump "$OUT/du-partition-$rg_fs-ui.log" partition
          bounded 300 "$AQUA" screencapture -x "$OUT/du-partition-$rg_fs-fail.png" > /dev/null 2>&1 || true
          du_recover
        fi
      else
        notok "Disk Utility Partition tab ($rg_fs): UI step failed for '$rg_want'"
        sed 's/^/# /' "$W/du-part-$rg_fs.log"
        du_ui_dump "$OUT/du-partition-$rg_fs-ui.log" partition
        bounded 300 "$AQUA" screencapture -x "$OUT/du-partition-$rg_fs-fail.png" > /dev/null 2>&1 || true
        du_recover
      fi
    else
      notok "Disk Utility Partition tab ($rg_fs): could not attach/prep scratch disk"
    fi
    du_kill
    cleanup_disk
  done

  run_gui_sibling_case
  quit_disk_utility
}

gpt_map() {
  sudo -n gpt -r show "/dev/${1#/dev/}" 2>/dev/null | awk '/GPT part -/ { print $1, $2, $NF }'
}

# spec: the physical check on a 128 GB stick (2026-12-20): a Disk Utility Erase of one GPT partition added and removed
#       "Boot OS X" (Apple_Boot) helpers and retyped a sibling FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF. diskutil eraseVolume
#       on a 6 GiB image left the siblings alone (measured locally), so this goes through the GUI, on a 4 GiB sparse
#       image (only what is written takes space): the GPT may change the erased entry's type, nothing else.
# platform: MEASURED on 10.9.5 (local, diskutil eraseVolume on a GPT image): erasing a partition to a Windows-type
#           format, Apple's FAT32 as well as linuxfs's, makes the protective MBR a hybrid one; that is the OS's own
#           behaviour, recorded here but not failed
run_gui_sibling_case() {
  if [ -n "$du_abort" ]; then
    notok "Disk Utility Erase of one GPT partition: skipped after an unconfirmed sheet"
    return 0
  fi
  sb_img=$W/siblings.sparseimage
  rm -f "$sb_img"
  du_kill
  if ! bounded 600 hdiutil create -size 4g -type SPARSE -layout NONE "${sb_img%.sparseimage}" > "$W/sib-prep.log" 2>&1 ||
     ! out=$(bounded 600 hdiutil attach -nomount -noverify "$sb_img" 2>&1); then
    notok "Disk Utility Erase of one GPT partition: cannot make the sibling image"
    sed 's/^/# /' "$W/sib-prep.log"; printf '%s\n' "${out:-}" | sed 's/^/# /'
    return 0
  fi
  sb_disk=$(printf '%s\n' "$out" | awk '/^\/dev\/disk[0-9]+[ \t]/ { sub(/^\/dev\//, "", $1); print $1; exit }')
  refuse_if_boot_target "$sb_disk"
  if bounded 1200 diskutil partitionDisk "/dev/$sb_disk" 3 GPT JHFS+ SibA 1g JHFS+ OldGUISib 1g JHFS+ SibC R >> "$W/sib-prep.log" 2>&1 &&
     sb_part=$(part_by_name "$sb_disk" OldGUISib) && da_wait_dev "$sb_part" 300 >> "$W/sib-prep.log" 2>&1; then
    sb_before=$(gpt_map "$sb_disk")
    sb_n=$(echo "$sb_part" | sed 's/.*s//')
    if du_erase_tab OldGUISib "${sb_img##*/}" "$(fs_menu_name ext4)" "$(fs_gui_label ext4)" "$OUT/du-erase-siblings.png" > "$W/du-sib.log" 2>&1 &&
       wait_du_sheet_done >> "$W/du-sib.log" 2>&1 &&
       wait_du_result part "$sb_part" ext4 "$(fs_gui_label ext4)" 600 >> "$W/du-sib.log" 2>&1; then
      sb_after=$(gpt_map "$sb_disk")
      sb_want=$(printf '%s\n' "$sb_before" | awk -v n="$sb_n" 'NR == n { $3 = "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7" } { print }')
      if [ "$sb_after" = "$sb_want" ]; then
        ok "Disk Utility Erase of one GPT partition (ext4): siblings keep their offsets, sizes and types; no partition added or removed"
      else
        notok "Disk Utility Erase of one GPT partition (ext4): the GPT changed beyond the erased entry"
        printf '%s\n' "$sb_before" | sed 's/^/# before: /'
        printf '%s\n' "$sb_after" | sed 's/^/# after:  /'
      fi
      sudo -n fdisk "/dev/$sb_disk" 2>/dev/null | sed -n '/^ *[1-4]:/p' | sed 's/^/# mbr after: /'
    else
      notok "Disk Utility Erase of one GPT partition (ext4): the erase did not finish"
      sed 's/^/# /' "$W/du-sib.log"
      printf '%s\n' "$sb_before" | sed 's/^/# before: /'
      gpt_map "$sb_disk" | sed 's/^/# after:  /'
      du_ui_dump "$OUT/du-erase-siblings-ui.log" erase
      du_recover
    fi
  else
    notok "Disk Utility Erase of one GPT partition: could not partition the sibling image"
    sed 's/^/# /' "$W/sib-prep.log"
  fi
  du_kill
  bounded 300 hdiutil detach -force "/dev/$sb_disk" > /dev/null 2>&1 || true
  rm -f "$sb_img"
}

expect_refusal() {
  er_fs=$1
  er_dev=${2#/dev/}
  er_pat=$3
  er_fmt=$(fmt_bin "$er_fs")
  er_rc=0
  sudo -n "$er_fmt" -v TEST "/dev/r$er_dev" > "$W/refuse.out" 2> "$W/refuse.err" || er_rc=$?
  echo "rc=$er_rc stdout=$(cat "$W/refuse.out") stderr=$(cat "$W/refuse.err")"
  echo "# refusal $er_fs on $er_dev: rc=$er_rc stdout=$(tr '\n' ' ' < "$W/refuse.out") stderr=$(tr '\n' ' ' < "$W/refuse.err")" >> "$(settle_notes_file)"
  [ "$er_rc" -ne 0 ] && cat "$W/refuse.out" "$W/refuse.err" | grep -Eqi "$er_pat"
}

# platform: MEASURED on 10.9.5 (run 50494595041): on a mounted slice, each formatter's own check refuses before the
#           linuxfs gate runs. mke2fs says the device is mounted; mkfs.f2fs exits 255 with nothing on stderr. MEASURED on 10.9.5 (run
#           50533372007, the "# refusal" notes): on the root slice and on a mounted slice its stdout says "Info: Mounted
#           device!" then "Error: Not available on mounted device!" (rc=255); on the whole boot disk "Error: Failed to open
#           the device!", with the linuxfs gate's "overlaps startup volume" on stderr. The pattern takes the Error line.
block_size_of() {
  diskutil info "/dev/${1#/dev/}" 2>/dev/null | sed -n 's/^ *Device Block Size: *\([0-9][0-9]*\) Bytes.*/\1/p' | head -n 1
}

raw_md5() {
  rm -f "$W/raw.bin"
  sudo -n dd if="/dev/r${1#/dev/}" of="$W/raw.bin" bs="$2" skip="$3" count="$4" 2> /dev/null || return 1
  [ "$(wc -c < "$W/raw.bin" | tr -d ' ')" = "$(($2 * $4))" ] || return 1
  md5 -q "$W/raw.bin"
}

slice_fingerprint() {
  fp_dev=${1#/dev/}
  fp_sz=$(size_bytes_of "$fp_dev")
  fp_bs=$(block_size_of "$fp_dev")
  [ -n "$fp_sz" ] && [ -n "$fp_bs" ] && [ "$fp_bs" -gt 0 ] || return 1
  fp_total=$((fp_sz / fp_bs))
  fp_n=$((2097152 / fp_bs))
  [ "$fp_n" -le "$fp_total" ] || fp_n=$fp_total
  fp_head=$(raw_md5 "$fp_dev" "$fp_bs" 0 "$fp_n") || return 1
  fp_tail=$(raw_md5 "$fp_dev" "$fp_bs" "$((fp_total - fp_n))" "$fp_n") || return 1
  fp_mid=none
  if [ "$fp_sz" -ge $((67108864 + 65536)) ]; then
    fp_mid=$(raw_md5 "$fp_dev" "$fp_bs" "$((67108864 / fp_bs))" "$((65536 / fp_bs))") || return 1
  fi
  echo "head=$fp_head tail=$fp_tail 64MiB=$fp_mid"
}

# platform: MEASURED on a local 10.9.5 Mac: the live root slice's first 2 MiB hashed differently three times in 6 s
#           (the HFS+ volume header and allocation bitmap), while its first 1024 bytes, its last 512-byte sector and
#           the H+ signature at 1024 held. Every formatter here would zero or rewrite those first.
#           The last sector alone proves little: it is zeros (md5 bf619eac0cdf3f68d496ea9344137e8b, read raw from the local
#           root slice). HFS+ keeps its alternate volume header 1024 bytes before the end (H+ there on a fresh local HFS+J
#           image, the last sector zero); on the local live root it read H+ and the same md5 four times over 6 s, so it is
#           hashed and its signature checked too. disk0's first 34 and last 33 sectors also held over those reads.
root_fingerprint() {
  rf_dev=${1#/dev/}
  rf_sz=$(size_bytes_of "$rf_dev")
  [ "$(block_size_of "$rf_dev")" = 512 ] && [ -n "$rf_sz" ] || { echo "root slice is not 512-byte sectors"; return 1; }
  rf_sig=$(sudo -n dd if="/dev/r$rf_dev" bs=512 skip=2 count=1 2> /dev/null | head -c 2)
  case "$rf_sig" in H+|HX) ;; *) echo "no HFS+ signature at 1024 on $rf_dev"; return 1 ;; esac
  rf_boot=$(raw_md5 "$rf_dev" 512 0 2) || return 1
  rf_asig=$(sudo -n dd if="/dev/r$rf_dev" bs=512 skip="$((rf_sz / 512 - 2))" count=1 2> /dev/null | head -c 2)
  case "$rf_asig" in H+|HX) ;; *) echo "no HFS+ alternate volume header signature at end-1024 on $rf_dev"; return 1 ;; esac
  rf_alt=$(raw_md5 "$rf_dev" 512 "$((rf_sz / 512 - 2))" 1) || return 1
  rf_last=$(raw_md5 "$rf_dev" 512 "$((rf_sz / 512 - 1))" 1) || return 1
  echo "sig=$rf_sig boot=$rf_boot altsig=$rf_asig alt=$rf_alt last=$rf_last"
}

# spec: tests/erase-mavericks.sh disk_fingerprint -- a whole disk's partition map, read raw: the first 34 blocks (protective
#       MBR, GPT header and entries) and the last 33 (backup entries and header); a refused format of the boot disk changes neither
disk_fingerprint() {
  df_dev=${1#/dev/}
  df_sz=$(size_bytes_of "$df_dev")
  df_bs=$(block_size_of "$df_dev")
  [ -n "$df_sz" ] && [ -n "$df_bs" ] && [ "$df_bs" -gt 0 ] || { echo "cannot size $df_dev"; return 1; }
  df_total=$((df_sz / df_bs))
  [ "$df_total" -ge 67 ] || { echo "$df_dev is too small to fingerprint"; return 1; }
  df_head=$(raw_md5 "$df_dev" "$df_bs" 0 34) || return 1
  df_tail=$(raw_md5 "$df_dev" "$df_bs" "$((df_total - 33))" 33) || return 1
  echo "head34=$df_head tail33=$df_tail"
}

expect_refusal_unwritten() {
  eu_fp=$1
  shift
  sync
  eu_before=$("$eu_fp" "$2") || { echo "cannot fingerprint /dev/r${2#/dev/} before: $eu_before"; return 1; }
  eu_rc=0
  expect_refusal "$@" || eu_rc=1
  sync
  eu_after=$("$eu_fp" "$2") || { echo "cannot fingerprint /dev/r${2#/dev/} after: $eu_after"; return 1; }
  echo "raw before: $eu_before"
  echo "raw after:  $eu_after"
  [ "$eu_before" = "$eu_after" ] || { echo "raw content of /dev/r${2#/dev/} changed during a refused format"; return 1; }
  return "$eu_rc"
}

mounted_refusal_pattern() {
  mr_gate=$1
  case "$2" in
    ext4) echo "$mr_gate|is mounted; will not make a filesystem here" ;;
    f2fs) echo "$mr_gate|Error: Not available on mounted device" ;;
    *) echo "$mr_gate" ;;
  esac
}

run_safety_refusals() {
  for sf_fs in ext4 ntfs f2fs xfs btrfs apfs; do
    check "safety refusal ($sf_fs): formatting root volume / ($root_bsd) refused" expect_refusal_unwritten root_fingerprint "$sf_fs" "$root_bsd" "$(mounted_refusal_pattern 'overlaps startup volume' "$sf_fs")"
  done
  for sf_fs in ext4 ntfs f2fs xfs btrfs; do
    check "safety refusal ($sf_fs): formatting whole boot disk ($root_whole) refused" expect_refusal_unwritten disk_fingerprint "$sf_fs" "$root_whole" "overlaps startup volume"
  done
  check "safety refusal (apfs): whole boot disk ($root_whole) rejected by wrapper" sh -c '
    rc=0; sudo -n "$1" -v TEST "/dev/r$2" > "$3" 2> "$4" || rc=$?; echo "rc=$rc stderr=$(cat "$4")"; [ "$rc" -eq 2 ]
  ' _ "$(fmt_bin apfs)" "$root_whole" "$W/refuse.out" "$W/refuse.err"

  bounded 600 mkfile 640m "$SCRATCH2" || { notok "safety refusal: cannot make 640m two-partition scratch image"; return 0; }
  if ! out=$(bounded 3000 hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage "$SCRATCH2" 2>&1); then
    notok "safety refusal: cannot attach two-partition scratch image"
    printf '%s\n' "$out" | sed 's/^/# /'
    return 0
  fi
  disk2=$(printf '%s\n' "$out" | awk '/^\/dev\/disk[0-9]+[ \t]/ { sub(/^\/dev\//, "", $1); print $1; exit }')
  [ -n "$disk2" ] || { notok "safety refusal: no disk node for two-partition scratch image"; return 0; }
  refuse_if_boot_target "$disk2"

  # platform: MEASURED on 10.9.5 (run 50494595041): an ext4 written into an Apple_HFS partition never mounts (DiskArbitration
  #           probes only HFS there, and linuxfs refuses Apple partition types), so the sibling is FAT32 (GPT Basic Data);
  #           a local 10.9.5 disk image showed diskutil mount re-probing a Basic Data slice rewritten in place
  # spec: build/fs-bundles.sh FSFormatMinimumSize -- MountedPart is over every minimum, so a refusal there is for being mounted
  check "safety refusal: create 2-partition GPT scratch disk" bounded 1200 diskutil partitionDisk "/dev/$disk2" GPT JHFS+ MountedPart 330m "MS-DOS FAT32" DATAPART R
  sf_mnt_dev=$(part_by_name "$disk2" MountedPart)
  sf_data_dev=$(part_by_name "$disk2" DATAPART)
  if [ -z "$sf_mnt_dev" ] || [ -z "$sf_data_dev" ]; then
    notok "safety refusal: could not locate MountedPart and DATAPART on $disk2"
    diskutil list "/dev/$disk2" 2>&1 | sed 's/^/# /'
    cleanup_disk2
    return 0
  fi
  if ! da_wait_dev "$sf_mnt_dev" 300; then
    notok "safety refusal: MountedPart ($sf_mnt_dev) did not mount"
    cleanup_disk2
    return 0
  fi
  sf_mnt_mp=$mp
  printf 'keep-mounted\n' > "$sf_mnt_mp/keep.txt" || { notok "safety refusal: cannot write keep.txt"; cleanup_disk2; return 0; }
  if ! unmount_clean "$sf_data_dev" "$(info "$sf_data_dev" 'Mount Point')"; then
    notok "safety refusal: could not unmount DATAPART ($sf_data_dev)"
    cleanup_disk2
    return 0
  fi

  for sf_fs in ext4 ntfs f2fs xfs btrfs apfs; do
    check "safety refusal ($sf_fs): formatting mounted partition ($sf_mnt_dev) refused" expect_refusal_unwritten slice_fingerprint "$sf_fs" "$sf_mnt_dev" "$(mounted_refusal_pattern mounted "$sf_fs")"
  done
  check "safety refusal: mounted sibling marker file remained intact" sh -c '[ "$(cat "$1")" = keep-mounted ]' _ "$sf_mnt_mp/keep.txt"
  check "safety allowed (ext4): formatting unmounted sibling DATAPART ($sf_data_dev) succeeds" sudo -n "$(fmt_bin ext4)" -v "my data" "/dev/r$sf_data_dev"
  check "safety allowed (ext4): mount formatted sibling DATAPART" sh -c '
    diskutil mount "/dev/$1" && [ "$(diskutil info "/dev/$1" | sed -n "s/^ *Type (Bundle): *//p" | sed "s/ *$//" | head -n 1)" = macfuse_ext4 ] ||
      { diskutil info "/dev/$1"; exit 1; }
  ' _ "$sf_data_dev"
  check "safety allowed: mounted sibling marker file still intact after sibling format" sh -c '[ "$(cat "$1")" = keep-mounted ]' _ "$sf_mnt_mp/keep.txt"
  unmount_clean "$sf_data_dev" "$(info "$sf_data_dev" 'Mount Point')" > /dev/null 2>&1 || true
  unmount_clean "$sf_mnt_dev" "$sf_mnt_mp" > /dev/null 2>&1 || true
  cleanup_disk2
}

# spec: .superpowers/sdd/2026-12-24-rename-format-ux/task-6-brief.md Step 4 -- First Aid Verify on a fresh volume, per formatter fs
# platform: MEASURED on 10.9.5 (run 51764827149, job 160034553193, a stub checker): diskutil verifyVolume/repairVolume and Disk
#           Utility's Verify Disk/Repair Disk all unmount the volume, run <Resources>/fsck_macfuse_<fs> -n|-y /dev/diskNsM as root from
#           diskmanagementd, print the checker's stdout and stderr, then mount it again; a checker exit 8 makes verifyVolume exit 1
#           and Disk Utility show "Disk Utility stopped verifying" with "This disk needs to be repaired"
fa_write_scripts() {
  cat > "$W/fa-click.scpt" <<'OSA' || return 1
on run argv
  set lib to load script POSIX file (item 2 of argv)
  set btn to item 1 of argv
  tell application "Disk Utility" to activate
  tell application "System Events" to tell process "Disk Utility" to set frontmost to true
  tell lib to set tg to tabGroup()
  tell application "System Events" to click radio button "First Aid" of tg
  delay 1
  tell lib to set tg to tabGroup()
  tell lib to set b to findEl(tg, "AXButton", btn, true)
  tell application "System Events" to click b
  return "clicked " & btn
end run
OSA
  cat > "$W/fa-state.scpt" <<'OSA' || return 1
on run argv
  set lib to load script POSIX file (item 2 of argv)
  set btn to item 1 of argv
  tell lib to set wi to mainWin()
  tell lib to set tg to tabGroup()
  set en to "?"
  try
    tell lib to set b to findEl(tg, "AXButton", btn, true)
    tell application "System Events" to set en to (enabled of b) as text
  end try
  set sh to "no sheet"
  tell application "System Events"
    tell process "Disk Utility"
      if exists sheet 1 of window wi then
        set sh to "SHEET:"
        set els to (get entire contents of sheet 1 of window wi)
        repeat with i from 1 to (count of els)
          try
            set e to item i of els
            if ((role of e) as text) is "AXStaticText" then set sh to sh & " " & ((value of e) as text)
          end try
        end repeat
      end if
    end tell
  end tell
  return "enabled=" & en & " " & sh
end run
OSA
}

# spec: tests/erase-mavericks.sh fa_cli VERB PART -- diskutil VERB on PART; FA_OUT holds its output, and PART must be mounted again within 30 s
fa_cli() {
  fc_rc=0
  bounded 3000 diskutil "$1" "/dev/$2" > "$W/fa-cli.out" 2>&1 || fc_rc=$?
  FA_OUT=$(cat "$W/fa-cli.out")
  sed 's/^/  /' "$W/fa-cli.out"
  da_wait_dev "$2" 300 > /dev/null || { echo "/dev/$2 was not mounted again within 30 s of diskutil $1"; return 2; }
  return "$fc_rc"
}

# spec: tests/erase-mavericks.sh fa_gui PART LABEL -- Verify Disk on the First Aid tab; passes when the button comes back with no sheet and PART is mounted again
fa_gui() {
  du_kill || return 1
  du_launch || return 1
  du_select_sidebar_row "$2" "${SCRATCH##*/}" volume || {
    du_ui_dump "$OUT/first-aid-$2-ui.log" firstaid
    echo "the sidebar, as Disk Utility shows it: $OUT/first-aid-$2-ui.log"
    du_recover
    return 1
  }
  bounded 300 "$AQUA" osascript "$W/fa-click.scpt" "Verify Disk" "$W/du-find.scpt" < /dev/null || { du_recover; return 1; }
  fg_i=0
  fg_s=
  while [ "$fg_i" -lt 120 ]; do
    sleep 2
    fg_i=$((fg_i + 1))
    fg_s=$(bounded 300 "$AQUA" osascript "$W/fa-state.scpt" "Verify Disk" "$W/du-find.scpt" 2>&1 < /dev/null)
    [ "$fg_i" -lt 3 ] || case $fg_s in enabled=true*) break ;; esac
  done
  bounded 300 "$AQUA" screencapture -x "$OUT/first-aid-$2.png" > /dev/null 2>&1 || true
  du_kill
  case $fg_s in
    "enabled=true no sheet") ;;
    *) echo "Disk Utility after Verify Disk: $fg_s"; return 1 ;;
  esac
  da_wait_dev "$1" 300 > /dev/null || { echo "/dev/$1 was not mounted again within 30 s of Verify Disk"; return 1; }
}

# spec: tests/erase-mavericks.sh run_first_aid FS -- on a fresh GPT volume, Verify passes and leaves it mounted; Repair runs where FS has one, else is refused with its reason
run_first_aid() {
  fa_fs=$1
  fa_label=FA$(printf '%s' "$fa_fs" | tr '[:lower:]' '[:upper:]')
  attach_nomount "$SCRATCH" || { notok "First Aid ($fa_fs): cannot attach the scratch image"; return 0; }
  if ! bounded 1200 diskutil eraseDisk "$(fs_pers "$fa_fs")" "$fa_label" GPT "/dev/$disk" > "$W/fa-erase.out" 2>&1 ||
     ! fa_part=$(data_part_of "$disk") || ! da_wait_dev "$fa_part" 300 > /dev/null; then
    notok "First Aid ($fa_fs): cannot make a fresh mounted volume"
    sed 's/^/# /' "$W/fa-erase.out"
    cleanup_disk
    return 0
  fi
  check "First Aid Verify on a fresh volume ($fa_fs): diskutil verifyVolume passes and mounts it again" fa_cli verifyVolume "$fa_part"
  check "First Aid Verify on a fresh volume ($fa_fs): the checker ran (no fsck_macfuse_$fa_fs refusal)" sh -c '
    printf "%s\n" "$1" | grep -q "Finished file system verification" && ! printf "%s\n" "$1" | grep -q "fsck_macfuse_[a-z0-9]*: disk"' _ "$FA_OUT"
  check "First Aid Repair on a fresh volume ($fa_fs): diskutil repairVolume passes and mounts it again" fa_cli repairVolume "$fa_part"
  check "First Aid Repair on a fresh volume ($fa_fs): and it is still writable" sh -c 'echo repaired > "$1/after-repair" && [ "$(cat "$1/after-repair")" = repaired ]' _ "$(info "$fa_part" 'Mount Point')"
  if [ -z "${du_abort:-}" ] && [ -f /usr/share/mip/loader.dylib ]; then
    check "First Aid Verify on a fresh volume ($fa_fs): Disk Utility's Verify Disk passes and mounts it again" fa_gui "$fa_part" "$fa_label"
  fi
  unmount_clean "$fa_part" "$(info "$fa_part" 'Mount Point')" > /dev/null 2>&1 || true
  if [ "$fa_fs" = ext4 ]; then
    # spec: tools/media-darwin.c checker_disk_refused -- the whole disk of a partitioned one is never checked, let alone repaired
    for fa_flag in -n -y; do
      fa_rc=0
      bounded 3000 sudo -n /System/Library/Filesystems/macfuse_ext4.fs/Contents/Resources/fsck_macfuse_ext4 $fa_flag "/dev/$disk" > "$W/fa.out" 2>&1 < /dev/null || fa_rc=$?
      check "First Aid (ext4): fsck_macfuse_ext4 $fa_flag refuses a partitioned whole disk (rc $fa_rc: $(grep 'linuxfs checker' "$W/fa.out" | tr '\n' ' '))" \
        sh -c '[ "$1" = 8 ] && grep -q "whole disk has partitions" "$2"' _ "$fa_rc" "$W/fa.out"
    done
  fi
  cleanup_disk
}

# spec: .superpowers/sdd/2026-12-24-rename-format-ux/task-6-review.md Critical 1 -- an F2FS volume whose superblocks name its own raw device
#       and a file of root's: First Aid refuses it, and the file is not touched. devs[0].path is 2201 bytes into each superblock (at 1024
#       and 5120), devs[1].path 68 after it (tests/lib/first-aid-images.sh's fa-f2fs-two.img, made by mkfs.f2fs -c)
run_first_aid_two_devices() {
  ft_img=$W/fa-f2fs-two.img ft_second=/private/tmp/linuxfs-fa-second
  gzip -dc "$1/fa-f2fs-two.img.gz" > "$ft_img" && gzip -dc "$1/fa-f2fs-2nd.img.gz" > "$W/fa-second" &&
    sudo -n cp "$W/fa-second" "$ft_second" && sudo -n chmod 600 "$ft_second" && attach_nomount "$ft_img" ||
    { notok "First Aid (f2fs): cannot set up the two-device volume"; return 0; }
  for ft_sb in 1024 5120; do
    perl -e 'print pack("a64", $ARGV[0])' "/dev/r$disk" | sudo -n dd of="/dev/$disk" bs=1 seek=$((ft_sb + 2201)) conv=notrunc 2> /dev/null
    perl -e 'print pack("a64", $ARGV[0])' "$ft_second" | sudo -n dd of="/dev/$disk" bs=1 seek=$((ft_sb + 2269)) conv=notrunc 2> /dev/null
  done
  ft_was=$(sudo -n shasum "$ft_second")
  for ft_flag in -n -y; do
    ft_rc=0
    bounded 3000 sudo -n /System/Library/Filesystems/macfuse_f2fs.fs/Contents/Resources/fsck_macfuse_f2fs $ft_flag "/dev/$disk" > "$W/fa.out" 2>&1 < /dev/null || ft_rc=$?
    check "First Aid (f2fs): fsck_macfuse_f2fs $ft_flag refuses a volume naming a second file (rc $ft_rc: $(tail -n 3 "$W/fa.out" | tr '\n' ' '))" \
      sh -c '[ "$1" = 8 ] && grep -q "names a second device" "$2"' _ "$ft_rc" "$W/fa.out"
  done
  check "First Aid (f2fs): and the file it names is not changed" [ "$(sudo -n shasum "$ft_second")" = "$ft_was" ]
  cleanup_disk
  sudo -n rm -f "$ft_second"
  rm -f "$ft_img" "$W/fa-second"
}

# spec: tests/erase-mavericks.sh run_first_aid_images -- each bundle's fsck_macfuse_<fs>, as First Aid runs it (root, the block device),
#       on the images job's clean and damaged images (tests/lib/first-aid-images.sh): Verify exits 0 and 8, Repair fixes what it can,
#       and a volume linuxfs has mounted is refused
run_first_aid_images() {
  fi_dir=$1
  for fi_fs in ext4 f2fs ntfs btrfs apfs; do
    fi_ck=/System/Library/Filesystems/macfuse_$fi_fs.fs/Contents/Resources/fsck_macfuse_$fi_fs
    for fi_kind in clean bad; do
      fi_img=$W/fa-$fi_fs-$fi_kind.img
      case $fi_kind in clean) fi_gz=$fi_dir/fa-$fi_fs.img.gz ;; bad) fi_gz=$fi_dir/fa-$fi_fs-bad.img.gz ;; esac
      gzip -dc "$fi_gz" > "$fi_img" || { notok "First Aid ($fi_fs): cannot unpack $fi_gz"; continue; }
      attach_nomount "$fi_img" || { notok "First Aid ($fi_fs): cannot attach $fi_kind image"; rm -f "$fi_img"; continue; }
      fi_rc=0
      bounded 3000 sudo -n "$fi_ck" -n "/dev/$disk" > "$W/fa.out" 2>&1 < /dev/null || fi_rc=$?
      case $fi_kind in clean) fi_want=0 ;; bad) fi_want=8 ;; esac
      check "First Aid ($fi_fs): fsck_macfuse_$fi_fs -n on a $fi_kind volume exits $fi_want (rc $fi_rc: $(tail -n 2 "$W/fa.out" | tr '\n' ' '))" [ "$fi_rc" = "$fi_want" ]
      if [ "$fi_kind" = clean ]; then
        case $fi_fs in btrfs|apfs)
          fi_rc=0
          bounded 3000 sudo -n "$fi_ck" -y "/dev/$disk" > "$W/fa.out" 2>&1 < /dev/null || fi_rc=$?
          check "First Aid ($fi_fs): fsck_macfuse_$fi_fs -y on a clean volume exits 0 (rc $fi_rc: $(tail -n 2 "$W/fa.out" | tr '\n' ' '))" [ "$fi_rc" = 0 ] ;;
        esac
      fi
      if [ "$fi_kind" = bad ]; then
        fi_rc=0
        bounded 3000 sudo -n "$fi_ck" -y "/dev/$disk" > "$W/fa.out" 2>&1 < /dev/null || fi_rc=$?
        case $fi_fs in
          ntfs)
            # spec: docs/DETAILS.md "First Aid" -- ntfsfix leaves the volume dirty, for chkdsk to finish: never "repaired"
            check "First Aid (ntfs): fsck_macfuse_ntfs -y fixes the basic damage, exits 8 and says chkdsk (rc $fi_rc: $(tail -n 1 "$W/fa.out"))" \
              sh -c '[ "$1" = 8 ] && grep -q "basic damage was fixed.*chkdsk" "$2"' _ "$fi_rc" "$W/fa.out"
            fi_rc=0
            bounded 3000 sudo -n "$fi_ck" -n "/dev/$disk" > "$W/fa.out" 2>&1 < /dev/null || fi_rc=$?
            check "First Aid (ntfs): and -n then exits 8, for the dirty flag alone (rc $fi_rc: $(tail -n 1 "$W/fa.out"))" \
              sh -c '[ "$1" = 8 ] && grep -q "marked dirty" "$2" && grep -q "processed successfully" "$2"' _ "$fi_rc" "$W/fa.out" ;;
          btrfs|apfs)
            check "First Aid ($fi_fs): fsck_macfuse_$fi_fs -y on a damaged volume exits 8 and says linuxfs cannot repair it (rc $fi_rc: $(tail -n 1 "$W/fa.out"))" \
              sh -c '[ "$1" = 8 ] && grep -q "linuxfs cannot repair it: .*\(no repair\|not safe\)" "$2"' _ "$fi_rc" "$W/fa.out" ;;
          *)
            check "First Aid ($fi_fs): fsck_macfuse_$fi_fs -y repairs the damaged volume (rc $fi_rc: $(tail -n 2 "$W/fa.out" | tr '\n' ' '))" [ "$fi_rc" = 0 ]
            fi_rc=0
            bounded 3000 sudo -n "$fi_ck" -n "/dev/$disk" > "$W/fa.out" 2>&1 < /dev/null || fi_rc=$?
            check "First Aid ($fi_fs): and -n then exits 0 (rc $fi_rc: $(tail -n 2 "$W/fa.out" | tr '\n' ' '))" [ "$fi_rc" = 0 ] ;;
        esac
      fi
      cleanup_disk
      case $fi_fs in btrfs|apfs)
        # spec: docs/DETAILS.md "First Aid" -- Verify and Repair of these never write
        check "First Aid ($fi_fs): and the $fi_kind image is byte for byte what it was" sh -c 'gzip -dc "$1" | cmp - "$2"' _ "$fi_gz" "$fi_img" ;;
      esac
      rm -f "$fi_img"
    done
  done
  # spec: docs/DETAILS.md "First Aid" -- Repair never writes an NTFS volume Windows is hibernated on, dirty or damaged as it may be, nor one Windows has not
  #       let go of, by its journal, nor one where either cannot be told; one whose hiberfil.sys is zeroes, or that Windows let go of, it still
  #       fixes. Verify of a sound one exits 0 and says so. A root directory whose index never ends does not hang either
  fi_ck=/System/Library/Filesystems/macfuse_ntfs.fs/Contents/Resources/fsck_macfuse_ntfs
  for fi_c in "hiber 0 Windows.is.hibernated" "hiber-dirty 8 Windows.is.hibernated" "hiber-bad 8 Windows.is.hibernated" "nofile 8 Windows.is.hibernated" \
              "noroot 8 whether.Windows.is.hibernated" "zero-bad 8 basic.damage.was.fixed" \
              "inuse 0 Windows.did.not.let.go" "inuse-dirty 8 Windows.did.not.let.go" "inuse-bad 8 Windows.did.not.let.go" \
              "badlog 8 whether.Windows.let.go" "let-go-bad 8 basic.damage.was.fixed" "loop 8 whether.Windows.is.hibernated"; do
    set -- $fi_c; fi_kind=$1 fi_want=$2 fi_says=$3
    fi_img=$W/fa-ntfs-$fi_kind.img fi_gz=$fi_dir/fa-ntfs-$fi_kind.img.gz
    gzip -dc "$fi_gz" > "$fi_img" || { notok "First Aid (ntfs): cannot unpack $fi_gz"; continue; }
    attach_nomount "$fi_img" || { notok "First Aid (ntfs): cannot attach the $fi_kind image"; rm -f "$fi_img"; continue; }
    fi_rc=0
    bounded 3000 sudo -n "$fi_ck" -n "/dev/$disk" > "$W/fa.out" 2>&1 < /dev/null || fi_rc=$?
    check "First Aid (ntfs): fsck_macfuse_ntfs -n on $fi_kind exits $fi_want (rc $fi_rc: $(tail -n 2 "$W/fa.out" | tr '\n' ' '))" [ "$fi_rc" = "$fi_want" ]
    case $fi_kind in hiber*|nofile)
      check "First Aid (ntfs): and says Windows is hibernated, not that the volume is damaged" \
        sh -c 'grep -q "Windows is hibernated on this disk" "$1" && ! grep -q "it is damaged" "$1"' _ "$W/fa.out" ;;
      inuse*)
      check "First Aid (ntfs): and says Windows did not let go of it, not that the volume is damaged" \
        sh -c 'grep -q "Windows did not let go of this disk" "$1" && ! grep -q "it is damaged" "$1"' _ "$W/fa.out" ;;
    esac
    fi_rc=0
    bounded 3000 sudo -n "$fi_ck" -y "/dev/$disk" > "$W/fa.out" 2>&1 < /dev/null || fi_rc=$?
    check "First Aid (ntfs): fsck_macfuse_ntfs -y on $fi_kind exits 8 and says why (rc $fi_rc: $(tail -n 1 "$W/fa.out"))" \
      sh -c '[ "$1" = 8 ] && grep -q "$2" "$3"' _ "$fi_rc" "$fi_says" "$W/fa.out"
    cleanup_disk
    if [ "$fi_kind" = zero-bad ] || [ "$fi_kind" = let-go-bad ]; then
      check "First Aid (ntfs): and the $fi_kind image was changed" sh -c '! gzip -dc "$1" | cmp -s - "$2"' _ "$fi_gz" "$fi_img"
    else
      check "First Aid (ntfs): and the $fi_kind image is byte for byte what it was" sh -c 'gzip -dc "$1" | cmp - "$2"' _ "$fi_gz" "$fi_img"
    fi
    rm -f "$fi_img"
  done
  # spec: docs/DETAILS.md "First Aid" -- features a newer macOS leaves, which apfsck does not know: named, not damage
  fi_img=$W/fa-apfs-mac.img
  gzip -dc "$fi_dir/fa-apfs-mac.img.gz" > "$fi_img"
  if attach_nomount "$fi_img"; then
    fi_rc=0
    bounded 3000 sudo -n /System/Library/Filesystems/macfuse_apfs.fs/Contents/Resources/fsck_macfuse_apfs -n "/dev/$disk" > "$W/fa.out" 2>&1 < /dev/null || fi_rc=$?
    check "First Aid (apfs): fsck_macfuse_apfs -n passes a volume with a newer macOS's features and names them (rc $fi_rc: $(tr '\n' ' ' < "$W/fa.out"))" \
      sh -c '[ "$1" = 0 ] && grep -q "not checked: Cloneinfo id epoch" "$2"' _ "$fi_rc" "$W/fa.out"
  else
    notok "First Aid (apfs): cannot attach the image with a newer macOS's features"
  fi
  cleanup_disk
  rm -f "$fi_img"
  fi_img=$W/fa-ext4-mounted.img
  gzip -dc "$fi_dir/fa-ext4.img.gz" > "$fi_img" || { notok "First Aid: cannot unpack the ext4 image"; return 0; }
  if attach_nomount "$fi_img" && bounded 600 diskutil mount "/dev/$disk" > /dev/null 2>&1 && da_wait_dev "$disk" 300 > /dev/null; then
    fi_rc=0
    bounded 3000 sudo -n /System/Library/Filesystems/macfuse_ext4.fs/Contents/Resources/fsck_macfuse_ext4 -n "/dev/$disk" > "$W/fa.out" 2>&1 < /dev/null || fi_rc=$?
    check "First Aid (ext4): a volume linuxfs has mounted is refused with exit 8, and says so (rc $fi_rc: $(cat "$W/fa.out"))" \
      sh -c '[ "$1" = 8 ] && grep -q "it is mounted" "$2"' _ "$fi_rc" "$W/fa.out"
    unmount_clean "$disk" "$mp" > /dev/null 2>&1 || true
  else
    notok "First Aid (ext4): cannot attach and mount the clean ext4 image"
  fi
  cleanup_disk
  rm -f "$fi_img"
}

# spec: tools/probe.c apfs_nx -- an APFS volume renamed and written to keeps its new name once attached again: linux-apfs-rw leaves
#       block 0 stale, so a name read through it comes back empty and the volume mounts as "Linux" (run 51796772017)
run_apfs_rename_reattach() {
  attach_nomount "$SCRATCH" || { echo "cannot attach the scratch image"; return 1; }
  ar_rc=0
  if ! bounded 1200 diskutil eraseDisk APFS APFSBEFORE GPT "/dev/$disk" || ! ar_part=$(data_part_of "$disk") ||
     ! da_wait_dev "$ar_part" 300; then
    echo "cannot make a mounted APFS volume"; ar_rc=1
  elif ! bounded 300 diskutil rename "/dev/$ar_part" APFSAFTER || [ "$(info "$ar_part" 'Volume Name')" != APFSAFTER ]; then
    echo "diskutil rename to APFSAFTER failed (Volume Name '$(info "$ar_part" 'Volume Name')')"; ar_rc=1
  else
    ar_mp=$(info "$ar_part" 'Mount Point')
    for ar_i in 1 2 3 4 5 6 7 8; do
      dd if=/dev/urandom of="$ar_mp/f$ar_i" bs=1048576 count=4 2> /dev/null || { echo "cannot write $ar_mp/f$ar_i"; ar_rc=1; break; }
    done
    rm -f "$ar_mp/f1" "$ar_mp/f3" "$ar_mp/f5"
    sync
    unmount_clean "$ar_part" "$ar_mp" || ar_rc=1
  fi
  cleanup_disk
  [ "$ar_rc" = 0 ] || return 1
  attach_automount "$SCRATCH" || { echo "cannot attach the scratch image again"; return 1; }
  ar_part=$(data_part_of "$disk") && da_wait_dev "$ar_part" 300 || { cleanup_disk; return 1; }
  ar_name=$(info "$ar_part" 'Volume Name') ar_mp=$(info "$ar_part" 'Mount Point')
  unmount_clean "$ar_part" "$ar_mp" > /dev/null 2>&1 || true
  cleanup_disk
  [ "$ar_name" = APFSAFTER ] && [ "$ar_mp" = /Volumes/APFSAFTER ] ||
    { echo "attached again, the volume is named '$ar_name' on '$ar_mp', not APFSAFTER"; return 1; }
}

# spec: docs/DETAILS.md "First Aid" -- an XFS bundle has no First Aid keys: what diskutil says is shown (a settle note), and is never that
#       the volume was found OK; the volume is mounted afterwards
run_xfs_no_first_aid() {
  attach_nomount "$SCRATCH" || return 1
  xn_rc=0
  if ! bounded 1200 diskutil eraseDisk XFS XFSNOFSCK GPT "/dev/$disk" || ! xn_part=$(data_part_of "$disk") || ! da_wait_dev "$xn_part" 300; then
    echo "cannot make a mounted XFS volume"; xn_rc=1
  else
    for xn_verb in verifyVolume repairVolume; do
      xn_v=0
      bounded 3000 diskutil "$xn_verb" "/dev/$xn_part" > "$W/xfs-fa.out" 2>&1 || xn_v=$?
      echo "# diskutil $xn_verb on XFS: rc=$xn_v $(tr '\n' ' ' < "$W/xfs-fa.out")" >> "$(settle_notes_file)"
      ! grep -qi 'appears to be OK' "$W/xfs-fa.out" || { cat "$W/xfs-fa.out"; xn_rc=1; }
    done
    da_wait_dev "$xn_part" 300 || xn_rc=1
    unmount_clean "$xn_part" "$mp" || xn_rc=1
  fi
  cleanup_disk
  return "$xn_rc"
}

rm -rf "$W"
mkdir -p "$W" || exit 1
CRASH0=$(crashes)
finish_ready=1
trap 'notok "erase-mavericks was signalled"; finish' INT TERM HUP

installed=$(awk '/<key>version<\/key>/ { getline; gsub(/.*<string>|<\/string>.*/, ""); print; exit }' "$P/mavergreen.plist")
[ "$installed" = "$VERSION" ] && ok "the installed manifest is $VERSION" || die "the installed manifest is '$installed', not $VERSION"

root_bsd=$(info / 'Device Identifier')
root_whole=$(info / 'Part of Whole')
[ -n "$root_whole" ] || root_whole=$(printf '%s\n' "$root_bsd" | sed 's/s[0-9][0-9]*$//')
[ -n "$root_bsd" ] && [ -n "$root_whole" ] || die "cannot determine root volume/boot disk (root_bsd='$root_bsd' root_whole='$root_whole')"
echo "# root volume: /dev/$root_bsd (whole boot disk: /dev/$root_whole)"

old_ntfs_takeover=$(defaults read dev.mavergreen.linuxfs NTFSTakeover 2>/dev/null || true)
ntfs_takeover_saved=1
defaults write dev.mavergreen.linuxfs NTFSTakeover -bool true || die "cannot enable NTFSTakeover"
old_apfs_write=$(defaults read dev.mavergreen.linuxfs APFSWrite 2>/dev/null || true)
apfs_write_saved=1
if defaults read dev.mavergreen.linuxfs APFSWrite > /dev/null 2>&1; then
  defaults delete dev.mavergreen.linuxfs APFSWrite || die "cannot unset APFSWrite"
fi

check "create ${SCRATCH_MB}m disposable raw scratch disk image" bounded 600 mkfile "${SCRATCH_MB}m" "$SCRATCH" || die "cannot create scratch image"

for fs in ext4 ntfs f2fs xfs btrfs apfs; do
  check "disk-image GPT ($fs): eraseDisk, auto-mount, rw/ro, export" run_scheme_case gpt image GPT "$fs" ""
done
if defaults write dev.mavergreen.linuxfs APFSWrite -bool false; then
  check "disk-image GPT (apfs, APFSWrite off): eraseDisk, auto-mount, ro" run_scheme_case gpt image GPT apfs "" no
  defaults delete dev.mavergreen.linuxfs APFSWrite || die "cannot unset APFSWrite"
else
  notok "cannot set APFSWrite off"
fi
for fs in ext4 ntfs f2fs xfs btrfs; do
  check "disk-image MBR ($fs): eraseDisk, auto-mount, rw, export" run_scheme_case mbr image MBR "$fs" ""
done
for fs in ext4 ntfs f2fs xfs btrfs; do
  check "disk-image APM ($fs): eraseDisk, auto-mount, rw, export" run_scheme_case apm image APM "$fs" ""
done
for fs in ext4 ntfs f2fs xfs btrfs; do
  check "disk-image partitionless ($fs): format, auto-mount, rw, export" run_whole_case whole image "$fs" ""
done
check "disk-image partitionless (apfs): refused with exit 2" run_whole_apfs_refusal image ""

for src in hfs fat32; do
  for fs in ext4 ntfs f2fs xfs btrfs apfs; do
    check "disk-image reformat $src -> $fs: old files gone, auto-mount, rw/ro, export" run_reformat_case reformat image "$src" "$fs" ""
  done
done
for fs in ext4 ntfs f2fs xfs; do
  check "disk-image reformat btrfs -> $fs: old files gone, auto-mount, rw, export" run_reformat_case reformat image btrfs "$fs" ""
done

# spec: tests/erase-mavericks.sh usb_same_disk -- before each destructive USB case, the disk is still the one detected: under the
#       MVM-SCRATCH-USB serial when that is how it was found, else the same byte size; always whole, USB, not the boot disk.
#       Once it is not, every remaining USB case fails without touching anything
usb_same_disk() {
  [ -z "$usb_lost" ] || { echo "USB disk identity already lost: $usb_lost"; return 1; }
  us_why=
  if is_boot_or_disk0 "$usb_disk"; then us_why="/dev/$usb_disk is now disk0 or the boot disk"
  elif [ "$(info "$usb_disk" Whole)" != Yes ]; then us_why="/dev/$usb_disk is no longer a whole disk"
  elif [ "$(info "$usb_disk" Protocol)" != USB ]; then us_why="/dev/$usb_disk has Protocol '$(info "$usb_disk" Protocol)', not USB"
  elif [ "$usb_match" = serial ]; then
    usb_whole_disks_with_serial MVM-SCRATCH-USB | grep -qx "$usb_disk" || us_why="/dev/$usb_disk is no longer under serial MVM-SCRATCH-USB"
  elif [ "$(size_bytes_of "$usb_disk")" != "$usb_bytes" ]; then
    us_why="/dev/$usb_disk is $(size_bytes_of "$usb_disk") bytes, not the $usb_bytes detected"
  fi
  [ -z "$us_why" ] && return 0
  usb_lost=$us_why
  echo "USB disk identity changed, refusing: $us_why"
  return 1
}

usb_case() {
  usb_same_disk || return 1
  "$@"
}

usb_lost=
if detect_usb_disk > "$W/usb-detect.log" 2>&1; then
  echo "# detected virtual USB disk: /dev/$usb_disk ($usb_match)"
  sed 's/^/# usb-detect: /' "$W/usb-detect.log"
  ioreg -r -w0 -c IOUSBMassStorageClass 2>/dev/null | head -n 40 | sed 's/^/# ioreg: /'
  usb_bytes=$(size_bytes_of "$usb_disk")
  # spec: tests/erase-mavericks.sh usb_floor -- detect_usb_disk enforces the 512 MiB floor on every path (tests/lib/usb-detect.sh
  #       usb_big_enough); here only an unreadable size, which usb_same_disk could not compare, stops the matrix
  if [ -z "$usb_bytes" ]; then
    notok "virtual USB disk /dev/$usb_disk: size unreadable"
  else
    check "virtual-USB ioreg/diskutil reports USB protocol" sh -c '[ "$(diskutil info "/dev/$1" | sed -n "s/^ *Protocol: *//p" | sed "s/ *$//" | head -n 1)" = USB ]' _ "$usb_disk"
    for fs in ext4 ntfs f2fs xfs btrfs apfs; do
      check "virtual-USB GPT ($fs): eraseDisk, auto-mount, rw/ro, export" usb_case run_scheme_case usb-gpt usb GPT "$fs" "$usb_disk"
    done
    for fs in ext4 ntfs f2fs xfs btrfs; do
      check "virtual-USB MBR ($fs): eraseDisk, auto-mount, rw, export" usb_case run_scheme_case usb-mbr usb MBR "$fs" "$usb_disk"
    done
    for fs in ext4 ntfs f2fs xfs btrfs; do
      check "virtual-USB APM ($fs): eraseDisk, auto-mount, rw, export" usb_case run_scheme_case usb-apm usb APM "$fs" "$usb_disk"
    done
    for fs in ext4 ntfs f2fs xfs btrfs; do
      check "virtual-USB partitionless ($fs): format, auto-mount, rw, export" usb_case run_whole_case usb-whole usb "$fs" "$usb_disk"
    done
    check "virtual-USB partitionless (apfs): refused with exit 2" usb_case run_whole_apfs_refusal usb "$usb_disk"
    for src in hfs fat32; do
      for fs in ext4 ntfs f2fs xfs btrfs apfs; do
        check "virtual-USB reformat $src -> $fs: old files gone, auto-mount, rw/ro, export" usb_case run_reformat_case usb-reformat usb "$src" "$fs" "$usb_disk"
      done
    done
    for fs in ext4 ntfs f2fs xfs; do
      check "virtual-USB reformat btrfs -> $fs: old files gone, auto-mount, rw, export" usb_case run_reformat_case usb-reformat usb btrfs "$fs" "$usb_disk"
    done
  fi
elif [ "${LINUXFS_ERASE_REQUIRE_USB:-0}" = 1 ]; then
  notok "virtual USB disk required (LINUXFS_ERASE_REQUIRE_USB=1), none detected: $(cat "$W/usb-detect.log")"
else
  echo "# no virtual USB disk: none under serial MVM-SCRATCH-USB, and no other is guessed at; to run the USB matrix on a disk you mean to destroy, set LINUXFS_ERASE_USB_DISK=diskN explicitly. Ran the disk-image matrix"
  sed 's/^/# usb-detect: /' "$W/usb-detect.log"
fi

run_gui_matrix

# spec: packaging/newfs-linuxfs -- F2FS over 5 TiB would never mount (patches/lkl/0021), so the formatter refuses it,
#       on a 6 TiB sparse image (only what is written takes space), and writes nothing
run_f2fs_size_refusal() {
  fz_img=$W/f2fs-6t.sparseimage
  rm -f "$fz_img"
  if ! bounded 600 hdiutil create -size 6t -type SPARSE -layout NONE "${fz_img%.sparseimage}" > "$W/f2fs-6t.log" 2>&1 ||
     ! out=$(bounded 600 hdiutil attach -nomount -noverify "$fz_img" 2>&1); then
    notok "F2FS over 5 TiB: cannot make a 6 TiB sparse image"
    sed 's/^/# /' "$W/f2fs-6t.log"
    return 0
  fi
  fz_disk=$(printf '%s\n' "$out" | awk '/^\/dev\/disk[0-9]+[ \t]/ { sub(/^\/dev\//, "", $1); print $1; exit }')
  refuse_if_boot_target "$fz_disk"
  fz_rc=0
  sudo -n "$(fmt_bin f2fs)" -v big "/dev/r$fz_disk" > "$W/f2fs-6t.out" 2>&1 || fz_rc=$?
  check "F2FS over 5 TiB: the formatter refuses a 6 TiB disk (exit $fz_rc)" [ "$fz_rc" = 1 ]
  check "F2FS over 5 TiB: and says why ($(head -n 1 "$W/f2fs-6t.out"))" grep -q 'only up to 5 TiB' "$W/f2fs-6t.out"
  check "F2FS over 5 TiB: and wrote nothing (the image is still about empty)" sh -c '[ "$(du -k "$1" | cut -f1)" -lt 4096 ]' _ "$fz_img"
  bounded 300 hdiutil detach -force "/dev/$fz_disk" > /dev/null 2>&1 || true
  rm -f "$fz_img"
}

du_write_scripts > /dev/null 2>&1 && fa_write_scripts || notok "First Aid: cannot write its AppleScripts"
for fs in ext4 ntfs f2fs btrfs apfs; do
  run_first_aid "$fs"
done
if [ -n "${LINUXFS_FA_IMAGES:-}" ]; then
  run_first_aid_images "$LINUXFS_FA_IMAGES"
  run_first_aid_two_devices "$LINUXFS_FA_IMAGES"
fi
check "First Aid (xfs): XFS has no checker, and diskutil verifyVolume never says it is OK" run_xfs_no_first_aid
check "APFS renamed and written to keeps its new name when attached again" run_apfs_rename_reattach

run_safety_refusals
run_f2fs_size_refusal

finish
