#!/bin/sh
# platform: host-agnostic -- stubs diskutil and ioreg
# spec: tests/lib/usb-detect.sh -- the USB Erase disk selection: multi-disk, hub-nested, duplicate, OpenCore-only
set -u
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib/usb-detect.sh"
bad=0
MIB=1048576
diskutil() {
  case "$1" in
    list) if [ $# -eq 1 ]; then for d in $LIST; do echo "/dev/$d"; done; else eval "printf '%s\n' \"\${PARTS_${2#/dev/}:-}\""; fi ;;
  esac
}
ioreg() { printf '%s\n' "$IOREG"; }
is_boot_or_disk0() { case "${1#/dev/}" in disk0|disk0s*) return 0 ;; esac; return 1; }
info() { case "$2" in Whole) echo Yes ;; Protocol) eval "echo \${PROTO_$1:-USB}" ;; esac; }
size_bytes_of() { eval "echo \${SIZE_$1:-}"; }

PARTS_oc='   1:                        EFI OpenCore                  100.0 MB   disk1s1'
PARTS_gpt='   1:                        EFI EFI                       209.7 MB   disk2s1
   2:       Microsoft Basic Data scratch                   400.0 MB   disk2s2'
HUB='+-o Hub  <class IOUSBDevice>
  | "USB Serial Number" = "HUB"
  +-o OC  <class IOUSBDevice>
  | | "USB Serial Number" = "OC1"
  | +-o IOMedia
  |   "BSD Name" = "disk1"
  +-o Scratch  <class IOUSBDevice>
  | | "USB Serial Number" = "MVM-SCRATCH-USB"
  | +-o IOMedia
  |   "BSD Name" = "disk2"
  +-o After  <class IOUSBDevice>
    | "USB Serial Number" = "Z"
    +-o IOMedia
      "BSD Name" = "disk3"'

run() {
  name=$1; want=$2
  out=$(detect_usb_disk 2>&1); rc=$?
  if [ "$want" = none ]; then
    [ "$rc" -ne 0 ] || { echo "FAIL $name: expected refusal, picked $usb_disk"; bad=1; return; }
  else
    detect_usb_disk >/dev/null 2>&1
    [ "$usb_disk" = "$want" ] || { echo "FAIL $name: wanted $want, got '$usb_disk'"; echo "$out" | sed 's/^/  /'; bad=1; return; }
  fi
  echo "ok $name"
}
reset() { LIST="disk0 disk1 disk2 disk3"; SIZE_disk1=$((100*MIB)); SIZE_disk2=$((640*MIB)); SIZE_disk3=$((2048*MIB))
  PARTS_disk1=$PARTS_oc; PARTS_disk2=; PARTS_disk3=; PROTO_disk3=USB; IOREG=$HUB; LINUXFS_ERASE_REQUIRE_USB=1; unset LINUXFS_ERASE_USB_DISK; }

reset; run "hub-nested layout, three USB disks: picks only the serial's own subtree" disk2
reset; PARTS_disk2=$PARTS_gpt; run "GPT-formatted scratch (EFI + data) is still accepted" disk2
reset; SIZE_disk3=$((640*MIB)); IOREG=$(printf '%s\n' "$HUB" | sed 's/"Z"/"MVM-SCRATCH-USB"/'); run "duplicate serial on two acceptable disks refuses" none
reset; IOREG=$(printf '%s\n' "$HUB" | sed 's/"OC1"/"MVM-SCRATCH-USB"/'); run "serial on OpenCore + scratch: OpenCore filtered, scratch chosen" disk2
reset; IOREG='+-o OC
  | "USB Serial Number" = "MVM-SCRATCH-USB"
  +-o IOMedia
    "BSD Name" = "disk1"'; run "serial hit on the OpenCore disk only: refuse" none
reset; SIZE_disk2=$((100*MIB)); run "serial disk outside 600-700 MiB under REQUIRE_USB: refuse" none
reset; IOREG=; run "fallback (no serial): exactly one in-range disk is chosen" disk2
reset; IOREG=; SIZE_disk3=$((640*MIB)); run "fallback with two in-range disks refuses" none
reset; IOREG=; PARTS_disk2=$PARTS_oc; SIZE_disk2=$((640*MIB)); SIZE_disk3=$((2048*MIB)); run "fallback: OpenCore-only 640 MiB disk refused, nothing else in range" none
reset; IOREG='+-o S
  | "USB Serial Number" = "MVM-SCRATCH-USB"
  +-o IOMedia
    "BSD Name" = "disk0"'; run "serial disk that is disk0: refuse" none
reset; unset LINUXFS_ERASE_REQUIRE_USB; IOREG=; LIST="disk0 disk3"; run "no REQUIRE_USB, one unrelated USB disk, no serial: none selected" none
reset; unset LINUXFS_ERASE_REQUIRE_USB; IOREG=; run "no REQUIRE_USB, an in-range USB disk but no serial: none selected" none
reset; unset LINUXFS_ERASE_REQUIRE_USB; run "no REQUIRE_USB, serial match: the serial's disk is selected" disk2
reset; unset LINUXFS_ERASE_REQUIRE_USB; IOREG=; LINUXFS_ERASE_USB_DISK=disk3; run "no REQUIRE_USB, LINUXFS_ERASE_USB_DISK names the disk: selected" disk3
reset; unset LINUXFS_ERASE_REQUIRE_USB; SIZE_disk2=$((256*MIB)); run "no REQUIRE_USB, serial disk under the 512 MiB matrix floor: refuse" none
reset; unset LINUXFS_ERASE_REQUIRE_USB; IOREG=; SIZE_disk3=$((256*MIB)); LINUXFS_ERASE_USB_DISK=disk3; run "explicit disk under the 512 MiB matrix floor: refuse" none
exit "$bad"
