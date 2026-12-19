# platform: macOS-only -- sourced by tests/erase-mavericks.sh on the 10.9 guest (diskutil, ioreg); tests/erase-usb-detect-test.sh runs it anywhere against stubs
# spec: tests/erase-mavericks.sh detect_usb_disk -- the disk the USB Erase matrix destroys: no match, a duplicate, the boot disk, an OpenCore/EFI-only image or a wrong size is a refusal
#   needs from the caller: is_boot_or_disk0, info, size_bytes_of; sets usb_disk, usb_match (explicit, serial or fallback) and
#   prints its reasoning
# spec: tests/erase-usb-detect-test.sh -- what may be picked without being named: only the disk under the MVM-SCRATCH-USB serial.
#   The "exactly one USB disk" fallback runs only under LINUXFS_ERASE_REQUIRE_USB=1, where usb_acceptable also bounds it to
#   600..700 MiB; otherwise no serial match means no USB disk, so a Mac with one unrelated USB drive attached never loses it

# spec: Mavergreen/mavericks-vm usb-disk-mb -- the scratch disk is 640 MiB; under LINUXFS_ERASE_REQUIRE_USB=1 the chosen disk must be 600..700 MiB
USB_SCRATCH_MIN_BYTES=629145600
USB_SCRATCH_MAX_BYTES=734003200
# spec: tests/erase-mavericks.sh usb_floor -- every chosen disk, however chosen, holds at least 512 MiB: smaller cannot hold the
#       GPT/MBR/APM layouts the USB cases build
USB_MATRIX_MIN_BYTES=536870912

# spec: tests/erase-usb-detect-test.sh -- the matrix floor, for every path (explicit, serial, fallback)
usb_big_enough() {
  ub_sz=$(size_bytes_of "$1")
  case "$ub_sz" in ''|*[!0-9]*) echo "reject $1: unknown size"; return 1 ;; esac
  [ "$ub_sz" -ge "$USB_MATRIX_MIN_BYTES" ] && return 0
  echo "reject $1: $ub_sz bytes is under the USB matrix's $USB_MATRIX_MIN_BYTES"
  return 1
}

# platform: BSD names of whole disks (diskN) inside the subtree of a USB device whose serial is $1, from ioreg -l. ioreg indents each
#           node's "+-o" by its depth, so a serial counts for its own node's subtree only, never for a hub's other children.
#           MEASURED on 10.9.5 (run 50533372007): this found the mavericks-vm scratch ("ioreg: whole disks under USB serial
#           MVM-SCRATCH-USB: disk1", "detected virtual USB disk: /dev/disk1 (serial)"); the hub nesting is the stub test's only.
usb_whole_disks_with_serial() {
  uw_serial=$1
  {
    ioreg -r -c IOUSBDevice -l -w0 2>/dev/null
    ioreg -r -c IOUSBHostDevice -l -w0 2>/dev/null
  } | awk -v want="$uw_serial" '
    /\+-o / { cur = index($0, "+-o"); if (active && cur <= mdepth) active = 0 }
    (index($0, "\"USB Serial Number\"") || index($0, "\"Serial Number\"")) && index($0, "\"" want "\"") { active = 1; mdepth = cur }
    active && /"BSD Name" = "disk[0-9]+"/ {
      line = $0; sub(/.*"BSD Name" = "/, "", line); sub(/".*/, "", line); print line
    }
  ' | sort -u
}

# spec: tests/erase-usb-detect-test.sh -- a boot image names OpenCore or has only EFI partitions; a GPT scratch disk (EFI plus data) is not one
usb_is_boot_image() {
  ub_list=$(diskutil list "/dev/$1" 2>/dev/null)
  if printf '%s\n' "$ub_list" | grep -qi 'OpenCore'; then
    return 0
  fi
  ub_parts=$(printf '%s\n' "$ub_list" | grep -cE '^ +[1-9][0-9]*:')
  ub_efi=$(printf '%s\n' "$ub_list" | grep -E '^ +[1-9][0-9]*:' | grep -c 'EFI')
  [ "$ub_efi" -gt 0 ] && [ "$ub_efi" -eq "$ub_parts" ]
}

# spec: tests/erase-usb-detect-test.sh -- whole, USB, not boot, not a boot image, sized right when a scratch is required
usb_acceptable() {
  ua_d=$1
  if is_boot_or_disk0 "$ua_d"; then echo "reject $ua_d: disk0 or boot disk"; return 1; fi
  if [ "$(info "$ua_d" Whole)" != Yes ]; then echo "reject $ua_d: not a whole disk"; return 1; fi
  ua_proto=$(info "$ua_d" Protocol)
  if [ "$ua_proto" != USB ]; then echo "reject $ua_d: Protocol '$ua_proto', not USB"; return 1; fi
  if usb_is_boot_image "$ua_d"; then echo "reject $ua_d: OpenCore/EFI-only boot image"; return 1; fi
  usb_big_enough "$ua_d" || return 1
  if [ "${LINUXFS_ERASE_REQUIRE_USB:-0}" = 1 ]; then
    ua_sz=$(size_bytes_of "$ua_d")
    case "$ua_sz" in ''|*[!0-9]*) echo "reject $ua_d: unknown size"; return 1 ;; esac
    if [ "$ua_sz" -lt "$USB_SCRATCH_MIN_BYTES" ] || [ "$ua_sz" -gt "$USB_SCRATCH_MAX_BYTES" ]; then
      echo "reject $ua_d: $ua_sz bytes is outside the 640 MiB scratch range $USB_SCRATCH_MIN_BYTES..$USB_SCRATCH_MAX_BYTES"
      return 1
    fi
  fi
  return 0
}

detect_usb_disk() {
  usb_disk=
  usb_match=
  if [ -n "${LINUXFS_ERASE_USB_DISK:-}" ]; then
    du_cand=${LINUXFS_ERASE_USB_DISK#/dev/}
    case "$du_cand" in
      disk[1-9]|disk[1-9][0-9]*) ;;
      *) echo "invalid LINUXFS_ERASE_USB_DISK='$LINUXFS_ERASE_USB_DISK'"; return 1 ;;
    esac
    if is_boot_or_disk0 "$du_cand"; then
      echo "LINUXFS_ERASE_USB_DISK=$du_cand refers to disk0 or boot disk"
      return 1
    fi
    if [ "$(info "$du_cand" Whole)" != Yes ]; then
      echo "LINUXFS_ERASE_USB_DISK=$du_cand is not a whole disk"
      return 1
    fi
    if [ "$(info "$du_cand" Protocol)" != USB ]; then
      echo "LINUXFS_ERASE_USB_DISK=$du_cand has Protocol '$(info "$du_cand" Protocol)', not USB"
      return 1
    fi
    usb_big_enough "$du_cand" || return 1
    usb_disk=$du_cand
    usb_match=explicit
    echo "explicit: LINUXFS_ERASE_USB_DISK=$du_cand"
    return 0
  fi

  # spec: Mavergreen/mavericks-vm usb-disk-mb -- the scratch disk is a usb-storage device with serial MVM-SCRATCH-USB; the OpenCore boot
  #       image is a second usb-storage device (no serial) on the same bus, so "first USB disk" is not enough: prefer the serial.
  du_all=$(diskutil list 2>/dev/null | awk '/^\/dev\/disk[0-9]+$/ { sub(/^\/dev\//, ""); print }')
  du_serial_names=$(usb_whole_disks_with_serial MVM-SCRATCH-USB)
  echo "ioreg: whole disks under USB serial MVM-SCRATCH-USB: $(echo $du_serial_names)"
  if [ -n "$du_serial_names" ]; then
    du_ok=; du_n=0
    for du_cand in $du_serial_names; do
      if ! printf '%s\n' "$du_all" | grep -qx "$du_cand"; then
        echo "reject $du_cand: not in diskutil list"
        continue
      fi
      if usb_acceptable "$du_cand"; then
        du_ok="$du_cand"; du_n=$((du_n + 1))
      fi
    done
    if [ "$du_n" -eq 1 ]; then
      usb_disk=$du_ok
      usb_match=serial
      echo "serial: MVM-SCRATCH-USB is $du_ok"
      return 0
    fi
    echo "serial MVM-SCRATCH-USB matched $du_n acceptable disks (need exactly 1); refusing to guess"
    return 1
  fi

  # platform: fallback when the serial cannot be matched (run 50533372007 matched it on 10.9.5; the fallback stays for a guest
  #           whose ioreg differs, e.g. another mavericks-vm QEMU): exactly one USB whole
  #           disk that passes the same checks, including the 600..700 MiB bound; every candidate's verdict is logged. Only under
  #           LINUXFS_ERASE_REQUIRE_USB=1: anywhere else an unnamed, unmatched USB disk is somebody's drive.
  if [ "${LINUXFS_ERASE_REQUIRE_USB:-0}" != 1 ]; then
    echo "no USB disk under serial MVM-SCRATCH-USB; without LINUXFS_ERASE_REQUIRE_USB=1 no other USB disk is guessed at (set LINUXFS_ERASE_USB_DISK=diskN to name one)"
    return 1
  fi
  du_ok=; du_n=0
  for du_cand in $du_all; do
    if usb_acceptable "$du_cand"; then
      du_ok="$du_cand"; du_n=$((du_n + 1))
    fi
  done
  if [ "$du_n" -eq 1 ]; then
    echo "fallback: no serial match; using $du_ok"
    usb_disk=$du_ok
    usb_match=fallback
    return 0
  fi
  echo "fallback: $du_n acceptable USB disks (need exactly 1)"
  return 1
}
