#!/bin/sh
# platform: macOS-only -- mounts Linux filesystems through Mavergreen macFUSE on a real Mac OS X 10.9 box (the acceptance job's guest)
# spec: .github/workflows/on-mavericks.yml -- the installed product on 10.9: the manifest is the run's version; the root
#       helper and the keychain keeper (linuxfs-agent) are running; `linuxfs mount` mounts ext4, btrfs, xfs, NTFS (ntfs3),
#       exFAT and f2fs images (lklfuse finding names exactly, with macFUSE's name pass-through, on the pinned 5.5.0-mavericks.5;
#       mount shows each as macfuse_<fs>, exFAT as plain macfuse; every linuxfs mount, these, DiskArbitration's and before login,
#       is read 64 KiB at a time: st_blksize 65536),
#       writes through each, unmounts, mounts again and reads it all back. Then DiskArbitration's six
#       bundles: ext4, btrfs, xfs, f2fs, NTFS (NTFSTakeover on) and APFS (APFSWrite on, the default; raw once more with it off, read-only), raw and GPT-wrapped, are mounted by an attach within 30 s (personality, Type (Bundle) macfuse_<fs>, Name (User Visible) the FSName, mount type macfuse_<fs>, reads, writes, unmount and mount, eject
#       leaves no lklfuse), each mount root's through the mount daemon (it is loaded, its socket root's 0666): in the table as
#       DiskArbitration says, no mount_macfuse failure, root's mount_macfuse -o allow_other with fsname=/dev/<bsd>, nodev and
#       nosuid, served by a _linuxfs lklfuse with uid=99,gid=99 (no lklfuse as root), no ?owner= entry and diskutil info naming
#       the disk, and unmounted and ejected by the user with no sudo (a refusal of root's mount marked STOP-AND-ASK:); once, on a
#       fresh image, the daemon's peer (the console user, outside macFUSE's admin_group) gets .fseventsd, and ls -ln shows what the
#       user wrote as the user's (noowners); tests/lib/xattr-images.sh's four ext4 images (one Mac-xattr scheme each, and one
#       mixing them), each mounted by an attach, a Finder label and the tag Parity set on each tagged file and a new one, read back
#       on the Mac, and returned for the fsck job's check-xattrs.sh; NTFS with NTFSTakeover off is Apple's; `linuxfs ignore` (an /etc/fstab noauto entry: ext4 by device, NTFS by
#       label; ext4 by a label with a space, written as LABEL=my\040data; each entry's type macfuse_<fs>) mounts nothing on a plain attach and never runs the mount program, `diskutil mount` mounts it, and after `linuxfs unignore` a plain attach does;
#       ReadOnly in the user's plist (read by the root mount program) mounts read-only; an /etc/fstab rw,owners line shows
#       Linux's ids, refuses the user's write to Linux root's 0644 file, and gives what the user makes to the user; a label with a slash or a control
#       character gets a safe /Volumes name; the encrypted APFS fixture shows the password dialog (screenshot), times out
#       with no mount, mounts through --password-stdin and the keeper's --offer, then from the login keychain with no dialog;
#       then the HFS+ parity census (tests/lib/parity.sh parity_census_all, whose header numbers its items; PARITY_STALL_N=0: item 3's loop is done with), which records, and gates only the items it
#       checks (item 1, Unicode names: on HFS+ and each linuxfs volume, created, listed and opened by both forms alike,
#       and every linuxfs census mount's lklfuse finding names exactly; item 4's held unmounts and ejects; item 5: Spotlight's indexing steps when the
#       guest will index the HFS+ control, .fseventsd on a linuxfs volume as on HFS+ and no fseventsd, mds or mdworker refused
#       on one (PARITY_MODE_FSEVENTS_DA, checked again now the mount daemon makes those mounts root's); each pair's linuxfs
#       volume root's and true to DiskArbitration, as in the cycles; item 6: Finder's properties and diskutil info's fields, a
#       custom .VolumeIcon.icns; item 7: the Trash's listing and Empty Trash, a tag and a label after a remount, and pathconf,
#       1 on the case-sensitive filesystems as on HFSX, 0 on case-insensitive APFS as on HFS+); then a user outside macFUSE's admin_group (lfs_nonadmin, made with dscl and
#       removed) mounts an ext4 image without the CLI's SHARE_OPT;
#       last, before login (the user's console session ended), an attached ext4 disk is mounted by root (as macfuse_ext4, nosuid and nodev) with allow_other and
#       served by lklfuse as _linuxfs (with a macFUSE that cannot serve /dev/fd/N the mount program refuses, and that is what is
#       checked: nothing mounted, the reason in system.log); with that lklfuse killed, diskutil unmount still works; nothing asks
#       the mount daemon before login (root's mount program never does). After login, the same ext4 mount must still serve the user's reads, Finder copy and eject.
#       No lklfuse ever runs as root. exFAT keeps no symlinks, hard links, modes or xattrs, and ntfs3 keeps no
#       POSIX mode without its acl option, so those are not asked of them. Any hang, new panic or new lklfuse crash report
#       fails it. Linux checks the images afterwards (on-mavericks.yml's fsck job).
#   usage: smoke-mavericks.sh VERSION IN OUT
#          VERSION is the run's version (the pkg installed). IN holds ext4, btrfs, xfs, ntfs, exfat, f2fs and apfs .img.gz
#          from tests/lib/probe-images.sh, gpt-<fs>.img.gz (each in its own partition type), gpt-ext4-basic.img.gz and gpt-enc.img.gz (tests/lib/gpt-wrap.py), gpt2-ext4.img.gz (tests/lib/twopart-images.sh), ext4-slash and
#          ext4-ctl .img.gz (tests/lib/label-images.sh), ext4-names.img.gz (tests/lib/unicode-images.sh) and ext4-xa-{ours,netatalk,fruit,mixed}.img.gz
#          (tests/lib/xattr-images.sh). OUT receives every image as it is after the run, gzipped (da-*.img.gz
#          are the disks DiskArbitration mounted, da-ext4-names.img.gz the Linux-made names as the census attached them; ctl-fat32.img.gz
#          is the census's FAT32 control; da-ext4.names (census-ext4.names in census-a, below) and da-ext4-names.names list, for
#          check-names.py, the names to find on da-ext4 (census-ext4) and da-ext4-names), the screenshots, and the
#          census's records in OUT/parity (tests/lib/parity.sh). Run as the guest's user over ssh, not root and not in
#          the console session: the steps that need it go through /usr/local/bin/guest-macosx-aqua.
#          Exits 77 where it cannot run (not 10.9, LINUXFS_DISPOSABLE_GUEST=1 unset, product not installed, wrong arguments); the
#          job sets LINUXFS_DISPOSABLE_GUEST=1 and treats 77 as failure, so shipyard's run-repo-tests.sh on a 10.9 developer Mac skips it.
#          LINUXFS_SMOKE_PART picks what runs (the split guest job runs one part a guest, side by side): all (unset or empty), all of the above
#          in order; smoke, all of it but the census; census-a, the installed product's checks, then the census's part a
#          (tests/lib/parity.sh parity_census_part: item 3, and items 1, 4 and 5); census-b, the same with part b (items 6 and 7, and Later). A
#          census part writes item 1's ext4 names on its own census-ext4.img (census-ext4.names), returns only the images its census wrote,
#          and runs no non-admin or before-login section. Any other value exits 1, before anything else.
set -u
# spec: tests/parity-test.sh smoke_part_set_once -- the part (smoke_part, a name nothing else in the smoke or the parity library uses), set once and checked first
smoke_part=${LINUXFS_SMOKE_PART:-all}
case $smoke_part in all | smoke | census-a | census-b) ;; *) echo "LINUXFS_SMOKE_PART is '$smoke_part': not all, smoke, census-a or census-b" >&2; exit 1 ;; esac
# spec: tests/parity-test.sh smoke_part_all_smoke -- part_runs smoke|census: this part runs the smoke's own sections (all, smoke), or the census (all, census-a,
#   census-b); each section is guarded whole: if part_runs X; then ... fi  # part_runs X
part_runs() { case $1:$smoke_part in smoke:all | smoke:smoke | census:all | census:census-*) return 0 ;; esac; return 1; }
# spec: tests/parity-test.sh smoke_returns_a_own -- part_returns IMAGE: finish returns IMAGE (W/img's) in OUT; a census part only the images its census
#   wrote there (census_unicode's census-ext4 and da-ext4-names), never the plain ones the smoke part returns, so no two parts upload one name
part_returns() { case $smoke_part:${1##*/} in census-*:census-ext4.img | census-*:da-ext4-names.img | all:* | smoke:*) return 0 ;; esac; return 1; }
# spec: tests/lib/parity.sh PARITY_CENSUS_MIN -- the census's deadline counts from the smoke's start
PARITY_T0=$(date +%s)
# spec: tests/lib/parity.sh syslog_since -- system.log is returned from here on (syslog_since)
LOG0=$(wc -l < /var/log/system.log 2> /dev/null | tr -d ' ') LOGHEAD=$(head -n 1 /var/log/system.log 2> /dev/null)
case "$(sw_vers -productVersion 2>/dev/null)" in 10.9*) ;; *) echo "not Mac OS X 10.9 -- skipping"; exit 77 ;; esac
[ "${LINUXFS_DISPOSABLE_GUEST:-0}" = 1 ] || { echo "makes and deletes a user, edits /etc/fstab and ends the console session: runs only where LINUXFS_DISPOSABLE_GUEST=1 says this Mac is a throwaway guest -- skipping"; exit 77; }
[ $# -eq 3 ] || { echo "usage: smoke-mavericks.sh VERSION IN OUT -- skipping"; exit 77; }
P=/usr/local/mavergreen/linuxfs
[ -f "$P/mavergreen.plist" ] || { echo "Linux Filesystems for Mavericks is not installed -- skipping"; exit 77; }
VERSION=$1
IN=$(cd "$2" && pwd) || exit 1
mkdir -p "$3" && OUT=$(cd "$3" && pwd) || exit 1
L=$P/bin/linuxfs
W=/private/tmp/linuxfs-smoke
n=0 bad=0 disk= login_changed=
tab=$(printf '\t')
# spec: tests/lib/settle.sh settle_flush -- each ok and not ok says first what a settle kept since the last (a timeout's # line, a not ok for
#       an lsof that failed), so it shows beside the check that follows the settle
ok() { settle_flush; n=$((n + 1)); echo "ok $n - $1"; }
notok() { settle_flush; n=$((n + 1)); echo "not ok $n - $1"; bad=1; }
# spec: tests/parity-test.sh smoke_check_log_kept -- the step's log is named before it runs (CK_LOG): settle_flush, in ok and notok, may say a
#       not ok first, which takes a number of its own
check() {
  what=$1; shift; CK_LOG=$W/step-$((n + 1)).log; ck_log=$CK_LOG
  if "$@" > "$ck_log" 2>&1; then ok "$what"; return 0; fi
  notok "$what (log follows)"; sed 's/^/# /' "$ck_log"; return 1
}
# spec: tests/parity-test.sh smoke_die_before_setup -- a die before finish can run (finish_ready: W made afresh and CRASH0 taken) only says why and exits
die() { notok "$1"; test -n "${finish_ready:-}" || exit 1; finish; }
# spec: tests/smoke-mavericks.sh header -- a hang fails: every wait is bounded, in tenths of a second
bounded() {
  t=$1; shift
  "$@" & bp=$!
  i=0; while kill -0 "$bp" 2>/dev/null; do
    i=$((i + 1)); [ $i -le "$t" ] || { kill -9 "$bp" 2>/dev/null; echo "hung: $*"; return 124; }
    sleep 0.1
  done
  wait "$bp"
}
# spec: tests/lib/parity.sh -- the census's library, and the system.log reader (syslog_since) finish shares with it:
#       sourced before anything can call finish
tests_dir=$(cd "$(dirname "$0")" && pwd) parity_lib=
if test -f "$tests_dir/lib/parity.sh"; then
  . "$tests_dir/lib/parity.sh"; parity_lib=1
fi
# spec: tests/lib/settle.sh settle -- each unmount and eject the smoke expects to work waits first for Finder and IconServicesAgent to close what
#       they opened on a volume just mounted (5 s at most); the census calls it too
. "$tests_dir/lib/settle.sh"
crashes() { ls "$HOME"/Library/Logs/DiagnosticReports/lklfuse_* /Library/Logs/DiagnosticReports/*.panic 2>/dev/null | wc -l | tr -d ' '; }
mountpoint_of() { "$L" status | awk -F"$tab" -v s="$1" '$2 == s { print $3; exit }'; }
pid_of() { "$L" status | awk -F"$tab" -v s="$1" '$2 == s { print $1; exit }'; }
finish() {
  # spec: tests/parity-test.sh smoke_finish_untraps_first -- a signal during finish does not start it again
  trap - INT TERM HUP
  test -z "${login_changed:-}" || restore_login
  # spec: tests/lib/parity.sh census_fsu_abort -- a census_busy_cycles fs_usage (root's) left by a signal
  #       or a die is stopped first
  test -z "${parity_lib:-}" || census_fsu_abort
  test -z "${na_made:-}" || nonadmin_remove > /dev/null 2>&1
  test -z "${OWNERS_TAG:-}" || owners_line_gone > /dev/null 2>&1
  for m in "$W"/mnt/*; do mount | grep -qF " on $m (" && { umount -f "$m" || diskutil unmount force "$m"; } > /dev/null 2>&1; done
  [ -z "$disk" ] || hdiutil detach -force "$disk" > /dev/null 2>&1
  defaults delete dev.mavergreen.linuxfs > /dev/null 2>&1
  [ "$(crashes)" = "$CRASH0" ] || { notok "no new panic or lklfuse crash report"; ls -l "$HOME"/Library/Logs/DiagnosticReports /Library/Logs/DiagnosticReports 2>&1 | sed 's/^/# /'; }
  for f in "$W"/img/*.img; do [ -f "$f" ] && part_returns "$f" && gzip -c "$f" > "$OUT/$(basename "$f").gz"; done
  # spec: .github/workflows/on-mavericks.yml -- the run's evidence comes back in OUT (copyback), uploaded even when this fails
  # platform: sudo logs every COMMAND= line to system.log, and OUT is uploaded publicly: nothing that names the keychain unlock or kcpassword goes in
  if test -n "$parity_lib"; then syslog_since "$LOG0" "$LOGHEAD" 2> /dev/null; else cat /var/log/system.log; fi | grep -v 'unlock-keychain\|kcpassword\|security -i' | tail -n 200000 > "$OUT/system.log"
  # spec: tests/lib/attach-retry.sh attach_retries -- a retried plain attach hides a stall, so the count is always said
  ar=$(attach_retries 2> /dev/null) || ar=0; echo "# attach retries: $ar"; ok "attach retries: $ar (each logged above as '# RETRIED attach-stall', listed in OUT/parity/attach-retries.txt)"
  echo "# OUT: $(ls -l "$OUT" | awk 'NR > 1 { printf "%s (%s) ", $NF, $5 }')"
  echo "1..$n"
  exit "$bad"
}
[ "$(id -u)" != 0 ] || { echo "run this as the guest's user, not root: volumes are mounted by users" >&2; exit 1; }
rm -rf "$W"; mkdir -p "$W/img" "$W/mnt" || exit 1
CRASH0=$(crashes)
# spec: tests/parity-test.sh smoke_traps_signals -- a signalled smoke (the job cancelled or timed out, ssh dropped) still runs finish: its cleanup, fs_usage's stop, the
#   copyback; set only now, with what finish reads in place (finish takes it away first)
finish_ready=1
trap 'notok "the smoke was signalled"; finish' INT TERM HUP

installed=$(awk '/<key>version<\/key>/ { getline; gsub(/.*<string>|<\/string>.*/, ""); print; exit }' "$P/mavergreen.plist")
[ "$installed" = "$VERSION" ] && ok "the installed manifest is $VERSION" || die "the installed manifest is '$installed', not $VERSION"
check "the root helper is running" pgrep -u 0 -f /Library/PrivilegedHelperTools/dev.mavergreen.linuxfs.helper
check "linuxfs status runs" "$L" status
imgfs=
for fs in ext4 btrfs xfs ntfs exfat f2fs; do
  if gunzip -c "$IN/$fs.img.gz" > "$W/img/$fs.img" 2> /dev/null; then imgfs="$imgfs $fs"
  else notok "$fs: no $IN/$fs.img.gz (a required image)"; fi
done
dd if=/dev/urandom of="$W/payload" bs=1024 count=4096 2> /dev/null || die "cannot make the payload"
if part_runs smoke; then
for fs in $imgfs; do
  case $fs in ntfs) want=ntfs3 ;; *) want=$fs ;; esac
  check "linuxfs-probe names $fs" sh -c '[ "$("$1" "$2" | cut -f 1)" = "$3" ]' _ "$P/libexec/linuxfs-probe" "$W/img/$fs.img" "$want"
done
fi  # part_runs smoke

posix() { case $1 in ext4|btrfs|xfs|f2fs) return 0 ;; *) return 1 ;; esac; }
links() { [ "$1" != exfat ]; }
write_through() {  # FS MOUNTPOINT
  cp "$W/payload" "$2/big" && cmp "$W/payload" "$2/big" &&
  mkdir "$2/d" && echo one > "$2/d/f1" && mv "$2/d/f1" "$2/d/moved" && [ ! -e "$2/d/f1" ] || return 1
  if links "$1"; then
    ln -s moved "$2/d/sym" && [ "$(readlink "$2/d/sym")" = moved ] &&
    ln "$2/d/moved" "$2/d/hard" && [ "$(stat -f %l "$2/d/moved")" = 2 ] &&
    xattr -w user.k v "$2/big" && [ "$(xattr -p user.k "$2/big")" = v ] || return 1
  fi
  if posix "$1"; then chmod 640 "$2/d/moved" && [ "$(stat -f %Lp "$2/d/moved")" = 640 ] || return 1; fi
}
read_back() {  # FS MOUNTPOINT
  cmp "$W/payload" "$2/big" && [ "$(cat "$2/d/moved")" = one ] && [ ! -e "$2/d/f1" ] || return 1
  if links "$1"; then
    [ "$(cat "$2/d/sym")" = one ] && [ "$(cat "$2/d/hard")" = one ] && [ "$(stat -f %l "$2/d/moved")" = 2 ] &&
    [ "$(xattr -p user.k "$2/big")" = v ] || return 1
  fi
  if posix "$1"; then [ "$(stat -f %Lp "$2/d/moved")" = 640 ] || return 1; fi
}
# platform: kill -0 on another user's pid (lklfuse as _linuxfs, root's sudo) fails with EPERM for this shell, so a wait on
#           such a pid asks ps -p instead; kill -0 stays only for this shell's own children (bounded's, the background attach)
# spec: build/package.sh MACFUSE_MIN -- from macFUSE 5.5.0-mavericks.30 a volume root names its parent, so Finder's copy
#       engine no longer fails a copy onto the volume with -50: root_parent MOUNTPOINT asks getattrlist (tests/lib/root-parent.py);
#       finder_copy MOUNTPOINT has Finder duplicate a file from the boot volume onto it, in the console session, and reads it back
root_parent() { mkdir -p "$1/rp-dir" && bounded 60 /usr/bin/python "$tests_dir/lib/root-parent.py" "$1" "$1/rp-dir"; _rp=$?; rmdir "$1/rp-dir"; return $_rp; }
finder_copy() {
  echo finder > "$W/finder-src" && rm -f "$1/finder-src" || return 1
  bounded 120 "${AQUA:-/usr/local/bin/guest-macosx-aqua}" osascript -e \
    "tell application \"Finder\" to duplicate (POSIX file \"$W/finder-src\" as alias) to (POSIX file \"$1\" as alias) with replacing" < /dev/null || return 1
  [ "$(cat "$1/finder-src" 2> /dev/null)" = finder ] || return 1
  rm -f "$1/finder-src" "$1/.DS_Store"
}
# spec: patches/lkl/0024-lklfuse-setvolname.patch -- DEV NAME: diskutil renames the mounted volume, and it and its mount point take NAME
da_rename() { bounded 300 diskutil rename "$1" "$2" && [ "$(info "$1" 'Volume Name')" = "$2" ] && [ "$(info "$1" 'Mount Point')" = "/Volumes/$2" ]; }
# spec: docs/DETAILS.md "Renaming a volume" -- DEV NAME: diskutil rename to NAME is refused and the Volume Name stays; diskutil's own
#       words go in a measured: line. The smoke guest has MIP (on-mavericks.yml), so this measures the command line with MIP
da_rename_refused() {
  drr_was=$(info "$1" 'Volume Name')
  if drr_out=$(bounded 300 diskutil rename "$1" "$2" 2>&1); then
    echo "measured: diskutil rename to '$2' was accepted: $(printf '%s' "$drr_out" | tr '\n' ' ')"; return 1
  fi
  echo "measured: diskutil rename to '$2' was refused: $(printf '%s' "$drr_out" | tr '\n' ' ')"
  [ "$(info "$1" 'Volume Name')" = "$drr_was" ]
}
# spec: patches/lkl/0024-lklfuse-setvolname.patch -- DEV OLD NAME: Finder, in the console session, renames disk OLD to NAME
finder_rename() {
  bounded 120 "${AQUA:-/usr/local/bin/guest-macosx-aqua}" osascript -e "tell application \"Finder\" to set name of disk \"$2\" to \"$3\"" > /dev/null || return 1
  fr_i=0; until [ "$(info "$1" 'Volume Name')" = "$3" ]; do fr_i=$((fr_i + 1)); [ $fr_i -le 30 ] || return 1; sleep 1; done
}
# spec: docs/DETAILS.md "Renaming a volume" -- a refused rename in Finder: what Finder says is recorded in OUT/finder-rename.log
#       (measured: lines) with a screenshot of each attempt, and the volume keeps its name. What UserNotificationCenter has up (the kext
#       alert, run 51721651522) is closed first, so no keystroke lands on it. finder_alerts LABEL lists Finder's
#       windows and sheets as System Events sees them; finder_restart closes what it left up and waits for Finder to show disk NAME
# platform: setvolname's EINVAL and ENAMETOOLONG look the same in Finder (run 51735509496, a,b with EINVAL, seventeen-bytes-x with
#           ENAMETOOLONG): AppleScript's set name fails with "The operation can't be completed. (-37)", and Finder's window shows
#           the alert "The name "NAME" can't be used. Try using a name with fewer characters, or with no punctuation marks." [OK]
finder_alerts_osa='set o to ""
tell application "System Events"
	tell process "Finder"
		set AppleScript'"'"'s text item delimiters to " | "
		repeat with w in (every window)
			set sr to "?"
			set t to ""
			set bs to ""
			try
				set sr to (subrole of w) as text
			end try
			try
				set t to (value of every static text of w) as text
			end try
			try
				set bs to (name of every button of w) as text
			end try
			set o to o & "window (" & sr & "): " & t & " [" & bs & "]" & linefeed
			try
				repeat with s in (every sheet of w)
					set o to o & "  sheet: " & ((value of every static text of s) as text) & " [" & ((name of every button of s) as text) & "]" & linefeed
				end repeat
			end try
		end repeat
	end tell
end tell
return o'
finder_alerts() {
  fa_o=$(bounded 300 "$AQUA" osascript -e "$finder_alerts_osa" 2>&1 < /dev/null) || fa_o="System Events could not: $fa_o"
  printf '%s\n' "$fa_o" | sed '/^ *$/d' | sed "s/^/measured: $1: Finder's windows: /"
}
finder_restart() {
  bounded 300 "$AQUA" killall Finder > /dev/null 2>&1 < /dev/null; sleep 3
  fs_i=0; until bounded 100 "$AQUA" osascript -e "tell application \"Finder\" to return exists disk \"$1\"" 2> /dev/null < /dev/null | grep -q true; do
    fs_i=$((fs_i + 1)); [ $fs_i -le 30 ] || return 1; sleep 1
  done
}
# spec: docs/DETAILS.md "Renaming a volume" -- as a user does it: the disk selected (Finder's reveal, else its select in the window
#       that opened, else on the desktop), Return, the
#       name typed, Return; no key is pressed unless the disk is what Finder has selected
finder_ui_rename_osa='on run argv
	set r to ""
	tell application "Finder"
		activate
		close every Finder window
		try
			reveal disk (item 1 of argv)
			set r to "revealed"
		on error e
			set r to "reveal: " & e
		end try
		delay 1
		set s to ""
		try
			set s to name of item 1 of (get selection)
		end try
		repeat with place in {"window", "desktop"}
			if s is not (item 1 of argv) then
				if (place as text) is "desktop" then close every Finder window
				try
					select disk (item 1 of argv)
					set r to r & "; selected in the " & place
				on error e
					set r to r & "; select in the " & place & ": " & e
				end try
				delay 1
				try
					set s to name of item 1 of (get selection)
				end try
			end if
		end repeat
		set r to r & "; selection: " & s
	end tell
	if s is not (item 1 of argv) then return r & "; no key pressed"
	tell application "System Events"
		set r to r & "; UI elements enabled: " & (UI elements enabled)
		tell process "Finder"
			set frontmost to true
			keystroke return
			delay 1
			keystroke (item 2 of argv)
			delay 0.5
			keystroke return
		end tell
	end tell
	delay 3
	return r
end run'
finder_rename_refused() {  # DEV OLD NAME
  frr_n=$((${frr_n:-0} + 1))
  bounded 100 "$AQUA" killall UserNotificationCenter > /dev/null 2>&1 < /dev/null
  frr_as=$(bounded 120 "$AQUA" osascript -e "tell application \"Finder\" to set name of disk \"$2\" to \"$3\"" 2>&1 < /dev/null); frr_rc=$?
  echo "measured: '$3' AppleScript (set name of disk): exit $frr_rc: $frr_as"
  bounded 600 "$AQUA" screencapture -x "$OUT/finder-rename-refused-$frr_n-as.png" > /dev/null 2>&1
  finder_alerts "'$3' AppleScript"
  sleep 10
  frr_v=$(info "$1" 'Volume Name'); echo "measured: '$3' AppleScript: 10 s later the Volume Name is '$frr_v'"
  finder_restart "$2" || echo "Finder did not show disk $2 again within 30 s"
  frr_ui=$(bounded 300 "$AQUA" osascript -e "$finder_ui_rename_osa" "$2" "$3" 2>&1 < /dev/null); frr_uirc=$?
  echo "measured: '$3' Finder's window (Return, typed, Return): exit $frr_uirc: $frr_ui"
  bounded 600 "$AQUA" screencapture -x "$OUT/finder-rename-refused-$frr_n-ui.png" > /dev/null 2>&1
  frr_fa=$(finder_alerts "'$3' Finder's window"); printf '%s\n' "$frr_fa"
  sleep 10
  bounded 600 "$AQUA" screencapture -x "$OUT/finder-rename-refused-$frr_n-ui-10s.png" > /dev/null 2>&1
  frr_v2=$(info "$1" 'Volume Name'); echo "measured: '$3' Finder's window: 10 s later the Volume Name is '$frr_v2'"
  finder_restart "$2" || echo "Finder did not show disk $2 again within 30 s"
  test "$frr_v" = "$2" && test "$frr_v2" = "$2" || return 1
  case $frr_as in *"(-37)"*) ;; *) echo "AppleScript's error is not -37"; return 1 ;; esac
  printf '%s\n' "$frr_fa" | grep -F "(AXDialog)" | grep -F "$3" | grep -q 'be used\.' || { echo "Finder showed no alert that the name cannot be used"; return 1; }
}
# spec: docs/DETAILS.md "Renaming a volume" -- DEV OLD A B: one script asks Finder to rename disk OLD to A and then, once Finder
#       has a disk named A (at once in run 51742208954: "Finder showed Fn one after 0.0 s", so A need not have reached the
#       filesystem yet), to B: B wins, on the disk and at its mount point, and stays
finder_rename_twice() {
  frt_o=$(bounded 300 "$AQUA" osascript -e 'on run argv
	tell application "Finder"
		set name of disk (item 1 of argv) to (item 2 of argv)
		set k to 0
		repeat until (exists disk (item 2 of argv)) or k > 100
			delay 0.1
			set k to k + 1
		end repeat
		set name of disk (item 2 of argv) to (item 3 of argv)
		return "Finder showed " & (item 2 of argv) & " after " & (k / 10) & " s"
	end tell
end run' "$2" "$3" "$4" 2>&1 < /dev/null); frt_rc=$?
  echo "measured: twice: exit $frt_rc: $frt_o"
  test "$frt_rc" = 0 || return 1
  frt_i=0; until [ "$(info "$1" 'Volume Name')" = "$4" ]; do frt_i=$((frt_i + 1)); [ $frt_i -le 30 ] || { echo "Volume Name: $(info "$1" 'Volume Name')"; return 1; }; sleep 1; done
  sleep 5
  echo "Volume Name: $(info "$1" 'Volume Name'), Mount Point: $(info "$1" 'Mount Point')"
  [ "$(info "$1" 'Volume Name')" = "$4" ] && [ "$(info "$1" 'Mount Point')" = "/Volumes/$4" ]
}
unmount_and_wait() {  # IMAGE MOUNTPOINT
  p=$(pid_of "$1")
  settle "$2"
  bounded 600 "$L" unmount "$2" || return 1
  [ -z "$p" ] || bounded 300 sh -c 'while ps -p "$1" > /dev/null; do sleep 0.1; done' _ "$p" || { echo "lklfuse $p did not exit"; return 1; }
  ! mount | grep -qF " on $2 (" || { echo "$2 is still mounted"; return 1; }
}
# spec: tools/fs.c macfuse_version -- macfuse_at_least A B C N: 0 when the guest's macFUSE (its manifest's version, compared by
#       number as tools/fs.c does) is A.B.C-mavericks.N or later
macfuse_at_least() {
  mfv=$(/usr/libexec/PlistBuddy -c 'Print :version' /usr/local/mavergreen/macfuse/mavergreen.plist 2> /dev/null) || return 1
  echo "$mfv" | sed 's/-mavericks[.]/./' | awk -F. -v want="$1 $2 $3 $4" 'NF == 4 { split(want, t, " "); for (i = 1; i <= 4; i++) if ($i + 0 != t[i] + 0) exit !($i + 0 > t[i] + 0); exit 0 } { exit 1 }'
}
# spec: patches/lkl/0012-lklfuse-darwin-unicode.patch lklfuse_names_option -- lklfuse says in the mount's log how it finds names: exact (macFUSE 5.5.0-mavericks.5
#       or later passes them through, -o nonorm_insensitive: no directory scan) or scanning (an older one); the guest runs
#       components/macfuse/version, 5.5.0-mavericks.5, so exact is what the census's item 1 steps run on
names_mode() { sed -n 's/^lklfuse: names: //p' "$HOME/Library/Logs/linuxfs/$1.log" 2> /dev/null | tail -n 1; }
names_are() { names_mode "$1" | grep -q "^$2 "; }   # IMAGE exact|scanning
# spec: tools/fsrules.c names -- item 2's six names, exactly (never the macfuse_ prefix as a family): the FSName Finder
#       shows as Format, and the mount type (macfuse_<fs>; exFAT, which has no bundle, plain macfuse)
fsname_of() { case $1 in ext4) echo 'Linux ext4 (linuxfs)' ;; ntfs) echo 'Windows NTFS (linuxfs)' ;; btrfs) echo 'Linux btrfs (linuxfs)' ;; xfs) echo 'Linux XFS (linuxfs)' ;; f2fs) echo 'Linux F2FS (linuxfs)' ;; apfs) echo 'APFS (linuxfs)' ;; *) return 1 ;; esac; }
type_of() { case $1 in exfat) echo macfuse ;; *) echo "macfuse_$1" ;; esac; }
volicon_of() { echo "/System/Library/Filesystems/macfuse_$1.fs/Contents/Resources/linuxfs.icns"; }   # the postinstall's volume icon
# spec: patches/lkl/0026-lklfuse-darwin-blksize.patch -- lklfuse gives every file st_blksize 65536 (stat -f %k), which is how much macFUSE asks for in
#       one request: the volume icon (the 1 MiB file IconServicesAgent reads after every mount), or the root if none is served. That
#       each request's offset is right (macFUSE's blocksize, 4096) is tests/data-integrity.sh's to check, on the same three mount paths
blksize_is() {  # MOUNTPOINT
  bf=$1/.VolumeIcon.icns; test -e "$bf" || bf=$1
  bk=$(stat -f %k "$bf" 2>&1); echo "stat -f %k $bf: $bk"; test "$bk" = 65536
}
# spec: docs/DETAILS.md "How disks are mounted" -- lklfuse's st_blksize leaves a volume's capacity the filesystem's own, and that is checked
#       exactly. df -k's total is statfs's f_blocks x f_bsize / 1024. LKL's ext4_statfs (fs/ext4/super.c, the pinned d0f76a77) makes
#       f_bsize the block size and f_blocks s_blocks_count less s_overhead; ext4_fill_super ignores the superblock's
#       s_overhead_clusters on every filesystem without bigalloc and counts it again with ext4_calculate_overhead (and a read-write
#       mount writes that count back, ext4_update_overhead), so the expectation is counted the same way from the image before it is
#       mounted: s_first_data_block, then per group the superblock and group descriptor blocks and the reserved GDT blocks where
#       ext4_bg_has_super says a backup lives (sparse_super's 0, 1 and powers of 3, 5 and 7; sparse_super2's two groups; every group
#       without sparse_super), the inode table and the two bitmaps, then the internal journal's blocks: its JBD2 superblock's s_maxlen
#       (big-endian, after the magic, in the journal inode's first block), which the kernel takes as j_total_len (not the inode's
#       i_size); its first block is the inode's first extent, or its first direct block without extents. A journal without that
#       magic, one whose extent tree is deeper than the inode (mke2fs lays a journal out contiguously, in the inode's own extents),
#       bigalloc, meta_bg and an external journal are refused, not counted. mke2fs counts the same independently and records it: the
#       count agrees with it on every layout of tests/fixtures/ext4-overhead (tests/parity-test.sh), and the smoke prints both.
#       A block size is a multiple of 1 KiB, so df's total is that count exactly; a block size taken from the mount option would
#       make it 16 or 64 times as much.
ext4_df_kib() {  # IMAGE: the KiB df -k must total for IMAGE, its overhead in blocks, and mke2fs's own count (s_overhead_clusters)
  perl -e '
    use strict; my $f = $ARGV[0]; open(my $fh, "<", $f) or die "$f: $!\n"; binmode $fh;
    my $rd = sub { my ($off, $len) = @_; seek($fh, $off, 0) or die "seek\n"; my $b = ""; read($fh, $b, $len) == $len or die "$f: short read at $off\n"; $b };
    my $sb = $rd->(1024, 1024);
    my $u32 = sub { unpack("V", substr($sb, $_[0], 4)) }; my $u16 = sub { unpack("v", substr($sb, $_[0], 2)) };
    $u16->(0x38) == 0xef53 or die "$f: no ext4 superblock\n";
    my ($compat, $incompat, $ro) = ($u32->(0x5c), $u32->(0x60), $u32->(0x64));
    $ro & 0x200 and die "$f: bigalloc (the kernel counts clusters)\n"; $incompat & 0x10 and die "$f: meta_bg (not counted here)\n";
    my $bs = 1024 << $u32->(0x18); my $is64 = $incompat & 0x80;
    my $blocks = $u32->(0x04) + ($is64 ? $u32->(0x150) * 4294967296 : 0);
    my ($first, $bpg, $ipg) = ($u32->(0x14), $u32->(0x20), $u32->(0x28));
    my $isz = $u32->(0x4c) >= 1 ? $u16->(0x58) : 128; my $dsz = $is64 ? $u16->(0xfe) : 32;
    my $groups = int(($blocks - $first + $bpg - 1) / $bpg);
    my $dpb = int($bs / $dsz); my $gdb = int(($groups + $dpb - 1) / $dpb);
    my $ipb = int($bs / $isz); my $itb = int(($ipg + $ipb - 1) / $ipb);
    my ($rgdt, @bk) = ($u16->(0xce), $u32->(0x24c), $u32->(0x250));
    my $root = sub { my ($a, $b) = @_; while (1) { return 0 if $a < $b; return 1 if $a == $b; return 0 if $a % $b; $a = int($a / $b) } };
    my $super = sub { my $g = shift; return 1 if $g == 0; return ($g == $bk[0] || $g == $bk[1]) ? 1 : 0 if $compat & 0x200;
      return 1 if $g <= 1 || !($ro & 1); return 0 unless $g & 1; return ($root->($g, 3) || $root->($g, 5) || $root->($g, 7)) ? 1 : 0 };
    my $ov = $first;
    for my $g (0 .. $groups - 1) { my $s = $super->($g); $ov += $s + ($s ? $gdb + $rgdt : 0) + $itb + 2 }
    if ($compat & 0x4) {
      my $ji = $u32->(0xe0); $ji or die "$f: an external journal\n";
      my ($jg, $jx) = (int(($ji - 1) / $ipg), ($ji - 1) % $ipg);
      my $d = $rd->(($first + 1) * $bs + $jg * $dsz, $dsz);
      my $it = unpack("V", substr($d, 8, 4)) + ($is64 && $dsz >= 64 ? unpack("V", substr($d, 0x28, 4)) * 4294967296 : 0);
      my $ino = $rd->($it * $bs + $jx * $isz, 0x70); my $ib = substr($ino, 0x28, 60); my $jb;
      if (unpack("V", substr($ino, 0x20, 4)) & 0x80000) {
        unpack("v", $ib) == 0xf30a && unpack("v", substr($ib, 2, 2)) or die "$f: the journal inode has no extents\n";
        unpack("v", substr($ib, 6, 2)) == 0 or die "$f: journal extent tree deeper than 1: not counted\n";
        $jb = unpack("V", substr($ib, 20, 4)) + unpack("v", substr($ib, 18, 2)) * 4294967296;
      } else { $jb = unpack("V", $ib) }
      my $j = $rd->($jb * $bs, 0x14);
      unpack("N", $j) == 0xc03b3998 or die "$f: no JBD2 superblock at the journal\x27s first block ($jb)\n";
      $ov += unpack("N", substr($j, 0x10, 4));
    }
    printf "%d %d %d\n", ($blocks - $ov) * $bs / 1024, $ov, $u32->(0x248);
  ' "$1"
}
df_total_exact() {  # MOUNTPOINT KIB: df -k's total for MOUNTPOINT is KIB exactly
  dt=$(df -k "$1" | awk 'NR == 2 { print $2 }')
  echo "df -k $1: total ${dt:-none} KiB; the filesystem's own: ${2:-unknown} KiB"; df -k "$1"
  test -n "$2" && test -n "$dt" && test "$dt" = "$2"
}
mount_type_is() {  # MOUNTPOINT TYPE: mount shows MOUNTPOINT as (TYPE, ...); prints mount's line for it
  l=$(mount | grep -F " on $1 ("); echo "$l"
  printf '%s\n' "$l" | grep -qF " on $1 ($2, "
}
# spec: cli/linuxfs share_opt -- item 5: cli/linuxfs passes its SHARE_OPT (root's
#       fseventsd and mds let in) only to a user macFUSE lets share a mount (in its admin_group, or allow_other on); one
#       outside both must still mount, without it. lfs_nonadmin is that user: made with dscl (hidden, staff alone, its
#       home NAH under W), used after the census, and removed before the before-login section, or by finish.
NA=lfs_nonadmin NAH=$W/nonadmin na_made= na_uid=
share_opt_of() { sed -n 's/^SHARE_OPT=//p' "$1" | head -n 1; }   # CLI: the SHARE_OPT the installed CLI passes
# spec: tests/parity-test.sh smoke_lklfuse_opts_whole -- lklfuse_opts_of UID MOUNTPOINT: the -o of the lklfuse UID runs serving MOUNTPOINT (its command's last argument),
#   whole: everything after " -o " but the image and MOUNTPOINT (volname may hold a space: "my data")
lklfuse_opts_of() {
  bounded 100 ps -axww -o uid=,command= 2> /dev/null < /dev/null | awk -v u="$1" -v m=" $2" '$1 == u && /lklfuse/ && !/awk/ && length($0) > length(m) && substr($0, length($0) - length(m) + 1) == m {
    i = index($0, " -o "); if (!i) exit
    r = substr($0, i + 4); r = substr(r, 1, length(r) - length(m)); sub(/ [^ ]*$/, "", r); print r; exit }'
}
no_share_opt() {  # UID MOUNTPOINT SHARE: that lklfuse runs with an -o, and SHARE is not one of its options
  o=$(lklfuse_opts_of "$1" "$2"); echo "lklfuse -o: ${o:-none found}; SHARE_OPT: ${3:-none}"
  test -n "$o" && test -n "$3" || return 1
  case ,$o, in *,"$3",*) return 1 ;; esac
}
nonadmin_unshared() {  # macFUSE's allow_other is off, and NA is outside its admin_group
  ao=$(sysctl -n vfs.generic.macfuse.tunables.allow_other 2> /dev/null) ag=$(sysctl -n vfs.generic.macfuse.tunables.admin_group 2> /dev/null) gs=$(id -G "$NA" 2> /dev/null)
  echo "allow_other ${ao:-unknown}, admin_group ${ag:-unknown}; $NA's groups: ${gs:-unknown}"
  test "$ao" = 0 && test -n "$ag" && test -n "$gs" || return 1
  for g in $gs; do test "$g" != "$ag" || return 1; done
}
# spec: tests/parity-test.sh smoke_nonadmin_make -- nonadmin_make IMAGE: NA made (na_made set before dscl is asked, so finish removes even a half-made one), hidden and
#   in staff alone, its home NAH holding a copy of IMAGE and mnt/; none made when NA exists already
nonadmin_make() {
  bounded 100 dscl . -read "/Users/$NA" > /dev/null 2>&1; nrc=$?
  if test "$nrc" -eq 0; then echo "$NA exists already: neither made nor removed here"; return 1; fi
  if test "$nrc" -eq 124; then echo "dscl did not answer within 10 s"; return 1; fi
  na_uid=$(bounded 100 dscl . -list /Users UniqueID 2> /dev/null | awk '{ u[$2] = 1 } END { for (i = 601; i < 700; i++) if (!(i in u)) { print i; exit } }')
  test -n "$na_uid" || { echo "no free UniqueID in 601-699"; return 1; }
  na_made=1
  bounded 600 sudo -n sh -c 'u=/Users/$1
    dscl . -create "$u" && dscl . -create "$u" UniqueID "$2" && dscl . -create "$u" PrimaryGroupID 20 &&
    dscl . -create "$u" UserShell /bin/sh && dscl . -create "$u" RealName "linuxfs smoke user" &&
    dscl . -create "$u" NFSHomeDirectory "$3" && dscl . -create "$u" IsHidden 1 &&
    mkdir -p "$3/mnt" && cp "$4" "$3/ext4.img" && chown -R "$2:20" "$3"' _ "$NA" "$na_uid" "$NAH" "$1"
}
# spec: tests/parity-test.sh smoke_nonadmin_unmount_once -- nonadmin_unmount NAH/mnt unmounted once (no retry, never forced) by root's diskutil, which DiskArbitration lets do
#   what it may refuse a user neither at the console nor an admin; said; its lklfuse gone within 30 s
nonadmin_unmount() {
  echo "unmounted by: sudo -n diskutil unmount $NAH/mnt"
  settle "$NAH/mnt"
  bounded 600 sudo -n diskutil unmount "$NAH/mnt" || return 1
  bounded 300 sh -c 'while ps -axww -o uid=,command= | awk -v u="$1" -v m=" $2" '"'"'$1 == u && /lklfuse/ && !/awk/ && substr($0, length($0) - length(m) + 1) == m { f = 1 } END { exit !f }'"'"'; do sleep 0.1; done' _ "$na_uid" "$NAH/mnt" || { echo "an lklfuse still serves $NAH/mnt"; return 1; }
  ! mount | grep -qF " on $NAH/mnt (" || false
}
nonadmin_remove() {  # NA and NAH removed, if this smoke made NA; NAH kept while its volume is mounted (never unmounted here)
  test -n "${na_made:-}" || return 0
  if mount | grep -qF " on $NAH/mnt ("; then
    echo "# non-admin: $NAH/mnt is still mounted, so $NAH is kept"; bounded 300 sudo -n dscl . -delete "/Users/$NA"
  else bounded 300 sudo -n sh -c 'dscl . -delete "/Users/$1"; rm -rf "$2"' _ "$NA" "$NAH"; fi
  na_made=
  bounded 100 dscl . -read "/Users/$NA" > /dev/null 2>&1; nrc=$?
  test "$nrc" -ne 0 && test "$nrc" -ne 124
}
# spec: tests/smoke-mavericks.sh part_runs -- ---- the smoke's own sections: each CLI mount ----
if part_runs smoke; then
# spec: tests/smoke-mavericks.sh blksize_is -- the contrast, recorded only: what the boot volume (HFS+, which holds W) reports for a file
: > "$W/blksize-control"
echo "# st_blksize on HFS+ (the boot volume, $(df "$W" | awk 'NR == 2 { print $NF }')): stat -f %k $W/blksize-control: $(stat -f %k "$W/blksize-control" 2>&1); every linuxfs mount below must say 65536"
for fs in $imgfs; do
  img=$W/img/$fs.img m=$W/mnt/$fs
  mkdir -p "$m"
  if test "$fs" = ext4; then e4=$(ext4_df_kib "$img") || e4=; echo "# ext4: df -k must total, overhead blocks, mke2fs's overhead: ${e4:-none (see above)}"; fi
  check "$fs: linuxfs mount" bounded 600 "$L" mount "$img" "$m"
  check "$fs: mount shows it as $(type_of "$fs")" mount_type_is "$m" "$(type_of "$fs")"
  check "$fs: it is read 64 KiB at a time (lklfuse's st_blksize 65536)" blksize_is "$m"
  if test "$fs" = ext4; then check "ext4: df -k's total is exactly the filesystem's own, counted from the image (${e4%% *} KiB)" df_total_exact "$m" "${e4%% *}"; fi
  echo "# $fs: lklfuse's names: $(names_mode "$fs.img")"
  if macfuse_at_least 5 5 0 5; then check "$fs: with macFUSE 5.5.0-mavericks.5 or later, lklfuse finds names exactly (-o nonorm_insensitive)" names_are "$fs.img" exact
  else check "$fs: with a macFUSE before 5.5.0-mavericks.5, lklfuse scans for names (no -o nonorm_insensitive, which it would refuse)" names_are "$fs.img" scanning; fi
  check "$fs: write, rename, symlink, hard link, chmod and xattr through the mount" write_through "$fs" "$m"
  check "$fs: getattrlist names the volume root's parent, and answers Finder's copy request" root_parent "$m"
  check "$fs: setattrlist sets the modification time alone (patches/lkl/0023: UTIME_OMIT)" bounded 60 /usr/bin/python "$tests_dir/lib/mtime-alone.py" "$m"
  check "$fs: Finder copies a file onto the volume" finder_copy "$m"
  check "$fs: linuxfs unmount, and lklfuse exits" unmount_and_wait "$img" "$m"
  # spec: patches/lkl/0024-lklfuse-setvolname.patch -- on a copy (later sections want each image's own label): a native name
  #       (lowercase, a space), which only DiskManagement's own check refuses, set as DiskArbitration sets one, and on the filesystem after
  if cp "$img" "$W/img/rn-$fs.img" && mkdir -p "$W/mnt/rn-$fs" && check "$fs: a copy mounts, to be renamed" bounded 600 "$L" mount "$W/img/rn-$fs.img" "$W/mnt/rn-$fs"; then
    check "$fs: a rename to a name mount would show differently (a,b) is refused (tools/fsrules.c fsrules_label_ok)" bounded 60 /usr/bin/python "$tests_dir/lib/volname.py" "$W/mnt/rn-$fs" "a,b" --refused
    check "$fs: setattrlist(ATTR_VOL_NAME) renames it (lx $fs)" bounded 60 /usr/bin/python "$tests_dir/lib/volname.py" "$W/mnt/rn-$fs" "lx $fs"
    check "$fs: the renamed copy unmounts" unmount_and_wait "$W/img/rn-$fs.img" "$W/mnt/rn-$fs"
    check "$fs: the filesystem's label is the new name (linuxfs-probe: $("$P/libexec/linuxfs-probe" "$W/img/rn-$fs.img" 2>&1 | cut -f 2))" \
      sh -c 'test "$("$1" "$2" | cut -f 2)" = "lx $3"' _ "$P/libexec/linuxfs-probe" "$W/img/rn-$fs.img" "$fs"
  fi
  rm -f "$W/img/rn-$fs.img"
  check "$fs: mount again" bounded 600 "$L" mount "$img" "$m"
  check "$fs: mount shows it as $(type_of "$fs") again" mount_type_is "$m" "$(type_of "$fs")"
  check "$fs: everything reads back" read_back "$fs" "$m"
  check "$fs: unmount again" unmount_and_wait "$img" "$m"
done
# spec: cli/linuxfs --
#       APFS, which 10.9 cannot read: with APFSWrite off, linuxfs mounts it read-only, unasked, and leaves the image as it found it
defaults write dev.mavergreen.linuxfs APFSWrite -bool false
gunzip -c "$IN/apfs.img.gz" > "$W/img/apfs.img" || die "cannot unpack $IN/apfs.img.gz"
cp "$W/img/apfs.img" "$W/apfs.before"
img=$W/img/apfs.img m=$W/mnt/apfs; mkdir -p "$m"
# spec: tools/probe.c apfs_label -- mkapfs makes it case-insensitive, so the probe's fourth field says nocase
check "apfs: linuxfs-probe names it, by its volume, and says nocase" sh -c 'test "$("$1" "$2")" = "$(printf "apfs\tTime Machine\t\tnocase")"' _ "$P/libexec/linuxfs-probe" "$img"
check "apfs: linuxfs mount" bounded 600 "$L" mount "$img" "$m"
check "apfs: mount shows it as macfuse_apfs" mount_type_is "$m" macfuse_apfs
check "apfs: the volume lists" ls -la "$m"
check "apfs: mounted read-only; a write is refused" sh -c '! ( echo x > "$1/c" ) 2>/dev/null' _ "$m"
check "apfs: status says ro" sh -c '"$1" status | grep -F "$2" | grep -q "ro\$"' _ "$L" "$m"
check "apfs: unmount, and lklfuse exits" unmount_and_wait "$img" "$m"
check "apfs: not one byte of the image changed" cmp "$W/apfs.before" "$img"
defaults delete dev.mavergreen.linuxfs APFSWrite
# spec: tools/fsrules.c fsrules_default_prefs -- APFSWrite is on by default: a plain linuxfs mount of APFS is read-write
# spec: tests/lib/parity.sh census_on -- on a copy: the census (part all) reads apfs.img as this section left it
img=$W/img/apfs-rw.img; cp "$W/apfs.before" "$img"
check "apfs, no prefs: linuxfs mount" bounded 600 "$L" mount "$img" "$m"
check "apfs, no prefs: status says rw" sh -c '"$1" status | grep -F "$2" | grep -q "rw\$"' _ "$L" "$m"
check "apfs, no prefs: a write reads back" sh -c 'echo x > "$1/c" && test "$(cat "$1/c")" = x' _ "$m"
check "apfs, no prefs: unmount, and lklfuse exits" unmount_and_wait "$img" "$m"
rm -f "$img"
fi  # part_runs smoke

# spec: tests/smoke-mavericks.sh header -- ---- DiskArbitration: the six bundles mount attached disks themselves (Mac OS X 10.9, no agent in the loop) ----
AQUA=/usr/local/bin/guest-macosx-aqua
UUID_PART=6C696E75-7866-7370-6172-740000000001   # tests/lib/gpt-wrap.py's partition GUID: the keychain account of its volume
info() { diskutil info "$1" 2> /dev/null | sed -n "s/^ *$2: *//p" | head -n 1; }
# spec: tests/lib/attach-retry.sh da_attach_retry -- item 3: Apple's plain-attach stall is retried once, printed and counted
. "$(cd "$(dirname "$0")" && pwd)/lib/attach-retry.sh"
# spec: tests/smoke-mavericks.sh header -- attach IMAGE with automount (no -nomount); disks = every /dev/disk node it made, disk = the whole disk
da_attach() {
  da_attach_retry "$1" || { echo "$out" | sed 's/^/# /'; return 1; }
  disks=$(printf '%s\n' "$out" | awk '/^\/dev\/disk/ { print $1 }' | tr '\n' ' ')
  disk=${disks%% *}; [ -n "$disk" ]
}
# spec: tests/smoke-mavericks.sh header -- the mounted node of disks within T tenths of a second: dev and mp
da_attach_nomount() {
  out=$(bounded 3000 hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage "$1" 2>&1) || { echo "$out" | sed 's/^/# /'; return 1; }
  disks=$(printf '%s\n' "$out" | awk '/^\/dev\/disk/ { print $1 }' | tr '\n' ' ')
  disk=${disks%% *}; [ -n "$disk" ]
}
da_wait() {
  i=0; while :; do
    for d in $disks; do
      if [ "$(info "$d" Mounted)" = Yes ]; then dev=$d; mp=$(info "$d" "Mount Point"); [ -n "$mp" ] && return 0; fi
    done
    i=$((i + 10)); [ $i -le "$1" ] || return 1; sleep 1
  done
}
# spec: tests/smoke-mavericks.sh header -- lklfuse processes, as "USER PID COMMAND"
# spec: tests/smoke-mavericks.sh header -- the lklfuse lines whose command ends in exactly MNT as its last argument (a mount point may hold spaces)
lklfuse_on() { lklfuses | awk -v m=" $1" 'length($0) > length(m) && substr($0, length($0) - length(m) + 1) == m'; }
lklfuses() { ps -axww -o user=,pid=,command= | awk '/lklfuse/ && !/awk/'; }
# spec: cli/linuxfs records -- the "USER PID COMMAND" line of each lklfuse serving MNT: root's mount's by its record (root_lklfuse_of:
#       its command ends in /dev/fd/N, never MNT), else the user path's (lklfuse_on)
lklfuse_serving() {
  ls_p=$(root_lklfuse_of "$1")
  if test -n "$ls_p"; then for ls_x in $ls_p; do ps -ww -o user=,pid=,command= -p "$ls_x" 2> /dev/null; done; else lklfuse_on "$1"; fi
}
lklfuse_has() { lklfuse_serving "$2" | grep -q "$1"; }
no_root_lklfuse() { lklfuses | awk '$1 == "root" { f = 1 } END { exit f }'; }
# spec: tools/fs.c mount_by_root -- before login: the lklfuse lines run by _linuxfs whose mountpoint is /dev/fd/N (root's mount)
lklfuse_fd() { lklfuses | awk '$1 == "_linuxfs" && $NF ~ /^\/dev\/fd\/[0-9]+$/'; }
lklfuse_fd_runs() { [ -n "$(lklfuse_fd)" ]; }
# spec: tools/fs.c mount_by_root -- no mount_macfuse root started outlives the mount program (it stops one that lingers);
#       macFUSE's own helper alone (MOUNT_MACFUSE), never the bundles' mount_macfuse_<fs>
no_root_mount_macfuse() { ! ps -axww -o user=,pid=,command= | awk '$1 == "root" && /mount_macfuse( |$)/ && !/awk/' | grep -q .; }
# spec: tools/fs.c mount_by_root -- waits up to $1 s (default 90, past mount(2)'s own give-up on INIT after about 50 s) for no root
#       mount_macfuse; prints ps when one is left
root_mount_macfuse_gone() {
  j=0; while ! no_root_mount_macfuse; do
    j=$((j + 1)); [ $j -le "${1:-90}" ] || { ps -axww -o user,pid,ppid,stat,etime,command | grep -i 'fuse\|linuxfs' | grep -v grep | sed 's/^/# left: /'; return 1; }
    sleep 1
  done
}
# spec: build/package.sh MACFUSE_MIN -- macFUSE 5.5.0-mavericks.4, below the install floor, carries the single-threaded-loop fix; lklfuse's
#       ending on SIGTERM on 10.9 is LKL's (patches/0011), .2 and .3 with it untested: 0 when the guest's macFUSE is at least .4
macfuse_term_fixed() { macfuse_at_least 5 5 0 4; }
# spec: tools/fs.c mount_by_root -- a daemon that dies leaves the mount unserved (see its use below): SIGTERM through sudo (the
#       process is _linuxfs's), 5 s; where macFUSE has the fix (macfuse_term_fixed) that must end it, and term_clean says so; else
#       (or if it does not) it is said and SIGKILL follows, 30 s: only a process still there after SIGKILL fails this function
term_clean=
kill_lklfuse() {
  term_clean=
  sudo -n kill "$1" || return 1
  bounded 50 sh -c 'while ps -p "$1" > /dev/null; do sleep 0.1; done' _ "$1" && { term_clean=1; return 0; }
  echo "# lklfuse ($1) was still running 5 s after SIGTERM while serving; SIGKILL"
  sudo -n kill -KILL "$1" || return 1
  bounded 300 sh -c 'while ps -p "$1" > /dev/null; do sleep 0.1; done' _ "$1"
}
mounted_by_root() { l=$(mount | grep -F " on $1 ("); echo "$l"; [ -n "$l" ] && ! echo "$l" | grep -q "mounted by"; }
# spec: tests/parity-test.sh smoke_da_unmount_sudo_lsof -- who holds a volume: sudo -n lsof on its mount point,
#       every user's open files on that filesystem, root's too (the directory walk it replaces, run as the user, saw only
#       the user's own). With DISK, also DiskArbitration's view of the disk, the mount table's line for MOUNTPOINT and
#       who has the disk's devices open: a linuxfs volume still mounted where DiskArbitration says it is not was item 4's
#       spurious busy eject (seen on CI): its mount was named linuxfs@rdiskN (f_mntfromname), so
#       DiskArbitration untied it from its disk at the next mount or unmount of any volume, and the disk's eject then
#       unmounted nothing and failed busy under the lklfuse still serving it. DiskArbitration's mounts are now named
#       /dev/diskN, as HFS+'s are
holders() {  # MOUNTPOINT [DISK]
  echo "#   sudo -n lsof $1:"; bounded 300 sudo -n lsof "$1" 2>&1 < /dev/null | sed 's/^/#     /' | head -n 20
  test -n "${2:-}" || return 0
  hd=${2#/dev/} hdv=
  for hn in "$hd" "${hd}s1"; do
    test -e "/dev/$hn" && hdv="$hdv /dev/$hn /dev/r$hn"
    hm=$(bounded 300 info "$hn" Mounted); test -z "$hm" || echo "#   DiskArbitration: $hn Mounted: $hm"
  done
  hl=$(bounded 100 mount < /dev/null | grep -F " on $1 ("); echo "#   mount: ${hl:-nothing on $1}"
  # shellcheck disable=SC2086  # the device nodes are words
  echo "#   sudo -n lsof$hdv:"; test -z "$hdv" || bounded 300 sudo -n lsof $hdv 2>&1 < /dev/null | sed 's/^/#     /' | head -n 20
}
# spec: tests/parity-test.sh smoke_eject_fails_once -- HFS+ showed 0 of 20 busy on CI, and ext4 0 of 20, so no retries are
#       left in the smoke: a busy volume is not retried, as HFS+'s would not need one: MOUNTPOINT settled (settle), then CMD once, its output printed; when it fails, who holds MOUNTPOINT (holders)
#       and the stop-and-ask's marker, and the failure stands (not ok), as a user's eject that fails would
busy_once() {  # MOUNTPOINT DISK|"" CMD...
  bo_mp=$1 bo_d=$2; shift 2
  settle "$bo_mp"
  bo_o=$(bounded 600 "$@" 2>&1); bo_rc=$?; test -z "$bo_o" || printf '%s\n' "$bo_o"
  test "$bo_rc" -eq 0 && return 0
  echo "# $* failed; who holds $bo_mp:"; holders "$bo_mp" $bo_d
  stop_and_ask "$bo_mp" "$*" "$bo_o" "${bo_was:-}"; return "$bo_rc"
}
# spec: tests/parity-test.sh smoke_stop_and_ask_unmount -- the user's unmount or eject of root's mount refused is
#       the stop-and-ask, not a busy volume's flake: when CMD failed (busy_once), when MOUNTPOINT is still
#       root's, or was before CMD (WAS, mount's line then: da_eject's ej_was, so an eject that unmounted the volume and was
#       refused the disk), one fixed marker line: always when diskutil says privilege or permitted; else when nothing says
#       busy (diskutil's busy or in use, or a holder in sudo -n lsof). A dissent alone is not busy: DiskArbitration words
#       its own refusals as dissents
stop_and_ask() {  # MOUNTPOINT CMD OUTPUT [WAS]
  if mounted_by_root "$1" > /dev/null; then sa_how="was refused"
  elif test -n "${4:-}" && ! printf '%s\n' "$4" | grep -q 'mounted by'; then sa_how=": the volume was unmounted, the eject was refused"
  else return 0; fi
  case $3 in
  *[Pp]rivilege*|*[Pp]ermitted*) ;;
  *[Bb]usy*|*"in use"*) return 0 ;;
  *) test -z "$(bounded 300 sudo -n lsof "$1" 2> /dev/null < /dev/null | sed 1d)" || return 0 ;;
  esac
  case $sa_how in :*) ;; *) sa_how=" $sa_how" ;; esac
  echo "STOP-AND-ASK: the user's $2 of root's mount at $1$sa_how (not a busy volume): $(printf '%s' "$3" | tr '\n' ' ' | sed 's/ *$//')"
}
da_unmount() { busy_once "$1" "" diskutil unmount "$1"; }  # MOUNTPOINT
login_unmount() { bounded 600 sudo -n diskutil unmount "$1" && ! mount | grep -qF " on $1 ("; }
# spec: cli/linuxfs image_lock -- login_lock IMG DEV: the lock file the CLI takes for DEV, a disk hdiutil attached from IMG: in
#       _linuxfs's lock directory, named for IMG's inode and device, with -sN for a partition. (Since every
#       DiskArbitration mount after login is root's and _linuxfs's too, so that directory holds many locks; the first is
#       not DEV's)
login_lock() {
  ll_p=; case ${2#/dev/} in disk*s*) ll_p=-s${2##*s} ;; esac
  printf '%s/linuxfs-image-%s-%s%s.lock\n' /private/var/db/linuxfs/Library/Caches/dev.mavergreen.linuxfs/locks \
    "$(ls -i "$1" | awk '{ print $1 }')" "$(stat -f %d "$1")" "$ll_p"
}
login_eject() {  # whole disk: ejected, and no _linuxfs lklfuse within 10 s
  bounded 600 sudo -n diskutil eject "$1" || return 1
  j=0; while [ -n "$(lklfuses | awk '$1 == "_linuxfs"')" ]; do j=$((j + 1)); [ $j -le 100 ] || { lklfuses; return 1; }; sleep 0.1; done
}
# spec: tests/parity-test.sh da_cycle_eject_split -- da_eject whole disk, mount point: the user's eject (no sudo); first, for da_lklfuse_gone, whether MP was mounted (ej_was) and the
#   pids of the lklfuse serving it (ej_pids: root's mount's, by its record; else the user path's, by its command)
da_eject() {
  da_settle_others "$1" "$2"
  ej_was=$(mount | grep -F " on $2 (")
  ej_pids=$(root_lklfuse_of "$2"); test -n "$ej_pids" || ej_pids=$(lklfuse_on "$2" | awk '{ print $2 }')
  bo_was=$ej_was; busy_once "$2" "$1" diskutil eject "$1"; ej_rc=$?; bo_was=; return "$ej_rc"
}
# spec: tests/parity-test.sh smoke_da_eject_settles_each -- da_settle_others DISK MP: an eject takes every volume of the disk, so each mounted partition
#   but MP (which busy_once settles) is settled too
da_settle_others() {
  mount | awk -v d="/dev/${1#/dev/}s" 'index($1, d) == 1 && substr($1, length(d) + 1) ~ /^[0-9]+$/ { sub(/^[^ ]* on /, ""); sub(/ \([^(]*$/, ""); print }' |
    while IFS= read -r dso_m; do test "$dso_m" = "$2" || settle "$dso_m"; done
}
pid_gone() { while ps -p "$1" > /dev/null 2>&1; do sleep 0.1; done; }  # PID
# spec: tests/parity-test.sh smoke_lklfuse_gone_no_pids -- da_lklfuse_gone MP: after da_eject, each of its ej_pids gone (30 s each), and no lklfuse whose command ends in MP within 10 s;
#   a mounted MP with no pid found (no record read: sudo refused) is not ok, said, never passed at once
da_lklfuse_gone() {
  test -n "$ej_pids" || test -z "$ej_was" || { echo "no lklfuse to wait on: no record of root's names $1, and no lklfuse's command ends in it (mount had: $ej_was)"; return 1; }
  for p in $ej_pids; do bounded 300 pid_gone "$p" || { echo "lklfuse $p still runs"; return 1; }; done
  j=0; while [ -n "$(lklfuse_on "$1")" ]; do
    j=$((j + 1)); [ $j -le 10 ] || { echo "lklfuse still on $1 ten seconds after the eject:"; lklfuses; ps -axww -o user=,pid=,command= | grep -i 'fuse' | grep -v grep; return 1; }
    sleep 1
  done
}
rw_works() { echo da > "$1/da-file" && [ "$(cat "$1/da-file")" = da ] && mkdir "$1/da-dir" && echo two > "$1/da-dir/f" && [ "$(cat "$1/da-dir/f")" = two ]; }
rw_reads() { [ "$(cat "$1/da-file")" = da ] && [ "$(cat "$1/da-dir/f")" = two ]; }
# spec: docs/DETAILS.md "Ownership" -- "Ignore ownership" checked (noowners, no /etc/fstab owners line): ls -ln shows MP/da-file, which the user
#   wrote, as the user's ids, as HFS+ shows an external disk's files (lklfuse's uid=99,gid=99 read as the caller's); owners_case shows
#   Linux's ids with it unchecked
da_user_ids() {  # MP
  dui=$(ls -ln "$1/da-file" | awk '{ print $3, $4 }'); echo "ls -ln: ${dui:-nothing} (want $(id -u) $(id -g))"
  test "$dui" = "$(id -u) $(id -g)"
}

# spec: tools/fsrules.c names -- item 2: the personality, Type (Bundle) macfuse_FS and Name (User Visible) FS's FSName
persona_is() {  # DEV PERSONALITY FS: on failure, what diskutil info said
  got=$(info "$1" 'File System Personality'); mnt=$(info "$1" Mounted)
  bun=$(info "$1" 'Type (Bundle)'); nam=$(info "$1" 'Name (User Visible)'); fsn=$(fsname_of "$3")
  test "$got" = "$2" && test "$bun" = "macfuse_$3" && test -n "$fsn" && test "$nam" = "$fsn" && test "$mnt" = Yes && return 0
  echo "personality '$got' (want '$2'), Type (Bundle) '$bun' (want 'macfuse_$3'), Name (User Visible) '$nam' (want '$fsn'), Mounted '$mnt'; diskutil info $1:"
  diskutil info "$1" 2>&1; return 1
}
# spec: tests/smoke-mavericks.sh header -- the disk hdiutil attached IMAGE as, if it is still attached
image_disk() { bounded 300 hdiutil info 2> /dev/null | awk -v p="$1" '/^image-path/ { sub(/^image-path[ \t]*:[ \t]*/, ""); cur = ($0 == p) } cur && /^\/dev\/disk[0-9]+[ \t]/ { print $1; exit }'; }
# spec: tests/smoke-mavericks.sh header -- a failing section never ends the smoke: whatever it attached is ejected before the next
cleanup_disk() {
  [ -z "$disk" ] || { bounded 600 diskutil eject "$disk" > /dev/null 2>&1 || bounded 300 hdiutil detach "$disk" > /dev/null 2>&1; }
  disk=
}
# spec: tests/parity-test.sh census_da_root_phantom -- the phantom mounts CI saw: DiskArbitration said Mounted: Yes with nothing
#       mounted, after macFUSE refused the mount (mount_macfuse: failed ... Operation not permitted). A mount is there only when the
#       mount table has it too: /dev/DEV on MP, of the bundle's type
da_mount_true() {  # DEV MP FS
  dmt_m=$(info "$1" Mounted)
  dmt_l=$(mount | awk -v s="/dev/${1#/dev/} on $2 (macfuse_$3," 'index($0, s) == 1')
  echo "DiskArbitration: Mounted: $dmt_m; mount: ${dmt_l:-nothing from /dev/${1#/dev/} on $2}"
  test "$dmt_m" = Yes && test -n "$dmt_l"
}
# platform: 10.9's /bin/sh is bash 3.2 in POSIX mode with xpg_echo, whose echo rewrites a backslash (sudo's COMMAND= lines
#   carry printf "%s\n"): so system.log's position (LINES|FIRST-LINE, for syslog_since) is made by printf, or it
#   would never match system.log again
log_pos() { printf '%s|%s\n' "$(wc -l < /var/log/system.log 2> /dev/null | tr -d ' ')" "$(head -n 1 /var/log/system.log 2> /dev/null)"; }
# spec: tests/lib/parity.sh syslog_since -- system.log since POS (log_pos's, or the census's census_log_pos: the same form), PARITY_SYSLOG's when the census library set it
log_since() { syslog_since "${1%%|*}" "${1#*|}" "${PARITY_SYSLOG:-/var/log/system.log}" 2> /dev/null; }
no_mount_failed() {  # POS: system.log since POS has no mount_macfuse or libfuse mount failure; prints any it has
  nmf=$(log_since "$1" | grep -e 'mount_macfuse: failed' -e 'fuse: mount failed')
  test -z "$nmf" || { printf '%s\n' "$nmf"; return 1; }
}
# spec: tools/fs.c ask_mountd -- a DiskArbitration mount after login is root's,
#   made through the mount daemon (tools/mountd.c), as before login: launchd holds its socket, root's 0666 (the peer check is
#   the gate), and starts it on demand
MOUNTD=dev.mavergreen.linuxfs.mountd MOUNTD_SOCK=/var/run/dev.mavergreen.linuxfs.mountd.sock
# spec: tests/parity-test.sh smoke_mountd_not_asked -- system.log since POS (through any turnover) has no line
#   of the daemon's (its ident, linuxfs-mountd) and none of a mount program's about it; prints any it has
mountd_not_asked() {  # POS
  mna_l=$(log_since "$1" | grep -e 'linuxfs-mountd\[' -e 'mount_[a-z0-9]*: .*mount daemon')
  test -z "$mna_l" || { printf '%s\n' "$mna_l"; return 1; }
}
mountd_ready() {  # launchd has the mount daemon loaded, and its socket is root's srw-rw-rw-
  bounded 100 sudo -n launchctl list "$MOUNTD" > /dev/null 2>&1 < /dev/null || { echo "sudo -n launchctl list $MOUNTD: not loaded"; return 1; }
  mr_s=$(stat -f '%Su %Sp' "$MOUNTD_SOCK" 2> /dev/null); echo "$MOUNTD_SOCK: ${mr_s:-no socket}"
  test "$mr_s" = "root srw-rw-rw-"
}
# spec: tools/fs.c mount_by_root -- root's mount of FS's bundle: mount shows no "mounted by" (root's), and nodev and nosuid;
#   since POS the mount program logged root's mount_macfuse -o allow_other,... with fsname=/dev/DEV and blocksize=4096, and the mount, served by
#   _linuxfs. A user mount there is the mount program's fallback (no daemon, or its "user"): named
da_root_mount() {  # MP DEV FS POS
  drm_l=$(mount | grep -F " on $1 (")
  if ! mounted_by_root "$1" > /dev/null; then
    case $drm_l in *"mounted by "*) drm_u=${drm_l##*mounted by }; echo "not root's mount: mounted by ${drm_u%)} (the user's own: the mount program's fallback)"; return 1 ;; esac
    echo "not root's mount: ${drm_l:-nothing on $1}"; return 1
  fi
  echo "mount: $drm_l"
  drm_o=${drm_l##* (}; drm_o=", ${drm_o%)}, "   # its options alone (MP may hold any word)
  case $drm_o in *", nodev, "*) ;; *) echo "mount's line for $1 has no nodev"; return 1 ;; esac
  case $drm_o in *", nosuid, "*) ;; *) echo "mount's line for $1 has no nosuid"; return 1 ;; esac
  drm_d=${2#/dev/} drm_s=$(log_since "$4")
  printf '%s\n' "$drm_s" | grep -F "mount_$3: $drm_d on $1: mount_macfuse -o allow_other," | grep -F "fsname=/dev/$drm_d," | grep -qF ",blocksize=4096," ||
    { echo "system.log since has no mount_$3: $drm_d on $1: mount_macfuse -o allow_other,... fsname=/dev/$drm_d,... blocksize=4096"; return 1; }
  printf '%s\n' "$drm_s" | grep -qF "mount_$3: $drm_d mounted on $1 by root, served by _linuxfs" ||
    { echo "system.log since has no mount_$3: $drm_d mounted on $1 by root, served by _linuxfs"; return 1; }
}
# spec: cli/linuxfs records -- root's records: the CLI's, run as _linuxfs (its home), one file per lklfuse named by its pid:
#   source, mount point, type, mode. A root mount's lklfuse serves /dev/fd/N, so its record is what names its mount point
LINUXFS_ROOT_STATE=/private/var/db/linuxfs/Library/Caches/dev.mavergreen.linuxfs/mounts
root_lklfuse_of() {  # MP: the pid of the live lklfuse whose record's mount point (field 2) is MP, read through sudo
  rlo_r=$(bounded 100 sudo -n sh -c 'for f in "$1"/*; do test -f "$f" || continue; printf "%s\t" "${f##*/}"; head -n 1 "$f"; done' _ "$LINUXFS_ROOT_STATE" 2> /dev/null < /dev/null) || return 0
  printf '%s\n' "$rlo_r" | awk -F"$tab" -v m="$1" '$3 == m { print $1 }' | while read -r rlo_p; do
    case $(ps -o command= -p "$rlo_p" 2> /dev/null) in *lklfuse*) echo "$rlo_p" ;; esac
  done
}
# spec: tools/fs.c become_run_user -- root makes the mount, _linuxfs serves it: that
#   lklfuse runs as _linuxfs, its -o mapping every file to uid=99,gid=99 (noowners); with owners (an /etc/fstab rw,owners line, POS
#   the attach's) it maps nothing (no uid=) and root's mount_macfuse -o has default_permissions; and no lklfuse runs as root
da_served() {  # MP [owners POS]
  dsv_p=$(root_lklfuse_of "$1"); test -n "$dsv_p" || { echo "no record of root's ($LINUXFS_ROOT_STATE) names a live lklfuse on $1"; return 1; }
  for dsv_x in $dsv_p; do
    dsv_l=$(ps -ww -o user=,command= -p "$dsv_x" 2> /dev/null); echo "lklfuse $dsv_x: $dsv_l"
    case $dsv_l in "_linuxfs "*) ;; *) echo "not run as _linuxfs"; return 1 ;; esac
    dsv_o=${dsv_l#* -o }; dsv_o=${dsv_o% /dev/fd/*}; dsv_o=${dsv_o% /dev/fd/*}
    if test "${2:-}" = owners; then
      case ,$dsv_o, in *,uid=*) echo "owners, yet its -o maps uid="; return 1 ;; esac
      log_since "$3" | grep -F "on $1: mount_macfuse -o " | grep -q 'default_permissions' ||
        { echo "owners, yet no root mount_macfuse -o with default_permissions on $1 in system.log since"; return 1; }
    else
      case ,$dsv_o, in *,uid=99,gid=99,*) ;; *) echo "its -o has no uid=99,gid=99"; return 1 ;; esac
    fi
  done
  no_root_lklfuse || { echo "an lklfuse runs as root:"; lklfuses | awk '$1 == "root"'; return 1; }
}
# spec: tests/parity-test.sh smoke_no_owner_pseudo -- DiskArbitration's "id = MP?owner=UID" is the entry it makes for
#   a mount it cannot tie to a disk (the linuxfs@rdiskN mounts CI saw); fsname=/dev/<bsd> ties it, so none appears since POS
no_owner_pseudo() {  # MP POS
  nop_l=$(log_since "$2" | grep -F "id = $1?owner=")
  test -z "$nop_l" || { printf '%s\n' "$nop_l"; return 1; }
}
# spec: tests/parity-test.sh smoke_da_info_node -- the positive side of no_owner_pseudo, in da_cycle alone (the census's pairs keep theirs):
#   diskutil info MP names DEV's node, so DiskArbitration ties the mount point to the disk
da_info_node() {  # MP DEV
  din_n=$(info "$1" "Device Node"); echo "diskutil info $1: Device Node ${din_n:-none} (want /dev/${2#/dev/})"
  test "$din_n" = "/dev/${2#/dev/}"
}
# spec: tools/mountd.c mountd_peer -- the non-admin proof:
#   the daemon's peer, the DiskArbitration mount program's credential, is the console user and outside macFUSE's
#   admin_group (it never has the user's groups), and still its request for DEV is ok and root's fseventsd is let in:
#   .fseventsd on the volume within 10 s of a write (or made at mount time). The image is what makes it mean that: fresh from
#   IN (made on Linux, never mounted on a Mac), so any .fseventsd on it is this mount's; what it holds is printed (ls -la)
mountd_unshared_peer() {  # DEV POS
  mup_d=${1#/dev/} mup_mp=$(info "$1" "Mount Point") mup_cu=$(stat -f %u /dev/console 2> /dev/null)
  mup_ag=$(sysctl -n vfs.generic.macfuse.tunables.admin_group 2> /dev/null) mup_s=$(log_since "$2")
  mup_p=$(printf '%s\n' "$mup_s" | sed -n 's/.*mountd: peer uid \([0-9]*\) groups \([0-9,]*\)$/\1 \2/p')
  echo "console uid ${mup_cu:-unknown}, admin_group ${mup_ag:-unknown}; the daemon's peers since: $(printf '%s\n' "$mup_p" | tr '\n' '|')"
  test -n "$mup_cu" && test -n "$mup_ag" && test -n "$mup_p" && test -n "$mup_mp" || return 1
  printf '%s\n' "$mup_p" | awk -v u="$mup_cu" -v g="$mup_ag" '{ if ($1 != u) bad = 1; n = split($2, a, ","); for (i = 1; i <= n; i++) if (a[i] == g) bad = 1 } END { exit bad }' ||
    { echo "a peer is not the console user, or is in admin_group"; return 1; }
  printf '%s\n' "$mup_s" | grep -qF "mountd: $mup_d on $mup_mp: ok (peer $mup_cu," || { echo "no mountd: $mup_d on $mup_mp: ok (peer $mup_cu, ...) since"; return 1; }
  echo fsevents > "$mup_mp/da-fsevents" || return 1
  bounded 100 sh -c 'while ! test -d "$1/.fseventsd"; do sleep 0.2; done' _ "$mup_mp"; mup_rc=$?
  rm -f "$mup_mp/da-fsevents"
  test "$mup_rc" -eq 0 || { echo "no .fseventsd on $mup_mp within 10 s of a write"; return 1; }
  echo ".fseventsd on $mup_mp: $(ls -la "$mup_mp/.fseventsd" 2>&1 | tr '\n' '|')"
}
# spec: tests/smoke-mavericks.sh header -- NAME IMAGE PERSONALITY KIND(rw|ro) VIA(raw|GPT): attach, mounted within 30 s, personality, reads and writes,
#       unmount then mount, eject, then it leaves no lklfuse; after each mount, root's (da_root_mount, da_served, no_owner_pseudo,
#       da_info_node), and the unmount and eject the user's own, with no sudo (a refusal is a stop-and-ask:
#       busy_once marks it STOP-AND-ASK:)
da_cycle() {
  nm=$1 img=$2 want=$3 kind=$4 via=$5 tag="$1 ($5)"
  pos=$(log_pos)
  da_attach "$img" || { notok "$tag: hdiutil attach"; disk=$(image_disk "$img"); cleanup_disk; return 1; }
  if ! da_wait 300; then
    notok "$tag: mounted by DiskArbitration within 30 s"; diskutil list | sed 's/^/# /'; cleanup_disk; return 1
  fi
  ok "$tag: $dev mounted at $mp within 30 s"
  check "$tag: the mount table has it: $dev on $mp, macfuse_$nm (no phantom mount)" bounded 300 da_mount_true "$dev" "$mp" "$nm"
  check "$tag: no mount_macfuse or libfuse mount failure in system.log since the attach" bounded 300 no_mount_failed "$pos"
  check "$tag: root's mount (no fallback to the user's own), nodev and nosuid; root's mount_macfuse -o allow_other with fsname=/dev/${dev#/dev/}" bounded 300 da_root_mount "$mp" "$dev" "$nm" "$pos"
  check "$tag: served by a _linuxfs lklfuse with uid=99,gid=99; none as root" bounded 300 da_served "$mp"
  check "$tag: no ?owner= entry for $mp (DiskArbitration ties it to $dev)" bounded 300 no_owner_pseudo "$mp" "$pos"
  check "$tag: diskutil info $mp names $dev" bounded 300 da_info_node "$mp" "$dev"
  # spec: tests/smoke-mavericks.sh mountd_unshared_peer -- once a smoke: the first ext4 cycle's
  if test "$nm.$via" = ext4.raw; then check "$tag: the mount daemon's peer is the console user outside admin_group, and gets .fseventsd" bounded 300 mountd_unshared_peer "$dev" "$pos"; sed -n 's/^\.fseventsd on /# .fseventsd on /p' "$CK_LOG"; fi
  check "$tag: diskutil info shows the personality $want, Type (Bundle) macfuse_$nm, Name (User Visible) '$(fsname_of "$nm")' and Mounted: Yes" persona_is "$dev" "$want" "$nm"
  check "$tag: mount shows it as macfuse_$nm" mount_type_is "$mp" "macfuse_$nm"
  check "$tag: root's mount is read 64 KiB at a time (lklfuse's st_blksize 65536)" blksize_is "$mp"
  check "$tag: no lklfuse runs as root" no_root_lklfuse
  if [ "$kind" = rw ]; then
    check "$tag: reads and writes work" rw_works "$mp"
    if test "$nm.$via.$kind" = ext4.raw.rw; then check "$tag: ls -ln shows what the user wrote as the user's ($(id -u) $(id -g)), as on HFS+ (noowners)" da_user_ids "$mp"; fi
  else
    check "$tag: it lists, and a write is refused (read-only)" sh -c 'ls "$1" > /dev/null && ! ( echo x > "$1/c" ) 2> /dev/null' _ "$mp"
    check "$tag: diskutil rename is refused, and the name stays" sh -c '! diskutil rename "$1" RNro > /dev/null 2>&1 && test "$(diskutil info "$1" | sed -n "s/^ *Volume Name: *//p")" != RNro' _ "$dev"
  fi
  # spec: docs/DETAILS.md "Volume icon" -- an ext4 volume with no icon of its own shows linuxfs's: lklfuse serves the bundle's
  #       linuxfs.icns as /.VolumeIcon.icns, which ls -a does not list, and the root's FinderInfo has kHasCustomIcon (0x0400, bytes 8-9)
  if [ "$nm.$via" = ext4.raw ] && [ -f "$(volicon_of ext4)" ]; then
    check "$tag: its lklfuse has volicon= the bundle's linuxfs.icns" lklfuse_has "volicon=$(volicon_of ext4)" "$mp"
    check "$tag: the root's FinderInfo has the custom-icon flag (xattr -px: $(xattr -px com.apple.FinderInfo "$mp" 2>&1 | tr -d ' \n' | cut -c 1-20))" \
      sh -c 'xattr -px com.apple.FinderInfo "$1" | tr -d " \n" | grep -q "^000000000000000004"' _ "$mp"
    check "$tag: ls -a does not list .VolumeIcon.icns" sh -c '! ls -a "$1" | grep -qx .VolumeIcon.icns' _ "$mp"
    check "$tag: its /.VolumeIcon.icns is the bundle's linuxfs.icns" cmp -s "$mp/.VolumeIcon.icns" "$(volicon_of ext4)"
    # spec: docs/DETAILS.md "Volume icon" -- the user's own icon: written over it (on a read-write mount), it lands on the disk and wins; removed,
    #       the linuxfs icon is back
    if [ "$kind" = rw ]; then
    check "$tag: writing over /.VolumeIcon.icns makes the volume's own, listed and served" \
      sh -c 'printf mine > "$1/.VolumeIcon.icns" && test "$(cat "$1/.VolumeIcon.icns")" = mine && ls -a "$1" | grep -qx .VolumeIcon.icns' _ "$mp"
    check "$tag: removing it brings the linuxfs icon back" sh -c 'rm "$1/.VolumeIcon.icns" && cmp -s "$1/.VolumeIcon.icns" "$2"' _ "$mp" "$(volicon_of ext4)"
    fi
  fi
  # spec: patches/lkl/0024-lklfuse-setvolname.patch -- after the icon checks, which find root's lklfuse by its record's mount point
  if [ "$kind.$via" = rw.raw ]; then
    # platform: diskutil rename takes a third-party filesystem's name only as 1-11 printable uppercase ASCII characters (DiskManagement's
    #       isValidName: "RNext4 does not appear to be a valid volume name for its file system", run 51655137938)
    rn=RN$(printf '%s' "$nm" | tr a-z A-Z)
    check "$tag: diskutil rename sets the filesystem's label ($rn), and the mount point follows" da_rename "$dev" "$rn"
    mp=$(info "$dev" 'Mount Point')
    if test "$nm" = ext4; then
      check "$tag: diskutil rename to 'rn lower' is refused, with MIP installed, and the name stays $rn" da_rename_refused "$dev" "rn lower" &&
        sed -n 's/^measured: /# /p' "$CK_LOG"
      check "$tag: Finder renames it (Fn ext4)" finder_rename "$dev" "$rn" "Fn ext4"; mp=$(info "$dev" 'Mount Point')
      # spec: tools/fsrules.c fsrules_label_ok -- a comma, and 17 bytes (ext4 takes 16)
      for rr in 'a,b' seventeen-bytes-x; do
        check "$tag: Finder's rename to '$rr' is refused: AppleScript's -37, an alert that the name can't be used, and the name stays Fn ext4" finder_rename_refused "$dev" "Fn ext4" "$rr"
        sed -n 's/^measured: //p' "$CK_LOG" | tee -a "$OUT/finder-rename.log" | sed 's/^/# /'
      done
      check "$tag: Finder renames it twice in quick succession (Fn one, then Fn two): the second wins" finder_rename_twice "$dev" "Fn ext4" "Fn one" "Fn two"
      sed -n 's/^measured: //p' "$CK_LOG" | tee -a "$OUT/finder-rename.log" | sed 's/^/# /'
      mp=$(info "$dev" 'Mount Point')
      check "$tag: linuxfs status shows its mount point now ($mp)" sh -c '"$1" status | awk -F"	" -v m="$2" "\$3 == m { f = 1 } END { exit !f }"' _ "$L" "$mp"
    fi
  fi
  rn_want=$(info "$dev" 'Volume Name')
  oldmp=$mp
  check "$tag: diskutil unmount" da_unmount "$mp"
  check "$tag: it is unmounted" sh -c '[ "$(diskutil info "$1" 2> /dev/null | sed -n "s/^ *Mounted: *//p")" = No ]' _ "$dev"
  pos=$(log_pos)
  check "$tag: diskutil mount" bounded 600 diskutil mount "$dev"
  if da_wait 300; then
    ok "$tag: mounted again at $mp"
    check "$tag: the mount table has it again: $dev on $mp, macfuse_$nm (no phantom mount)" bounded 300 da_mount_true "$dev" "$mp" "$nm"
    check "$tag: no mount_macfuse or libfuse mount failure in system.log since the mount" bounded 300 no_mount_failed "$pos"
    check "$tag: root's mount again, nodev and nosuid; root's mount_macfuse -o allow_other with fsname=/dev/${dev#/dev/}" bounded 300 da_root_mount "$mp" "$dev" "$nm" "$pos"
    check "$tag: served again by a _linuxfs lklfuse with uid=99,gid=99; none as root" bounded 300 da_served "$mp"
    check "$tag: no ?owner= entry for $mp again" bounded 300 no_owner_pseudo "$mp" "$pos"
    check "$tag: diskutil info $mp names $dev again" bounded 300 da_info_node "$mp" "$dev"
    [ "$kind" != rw ] || check "$tag: what was written reads back after remount" rw_reads "$mp"
    check "$tag: the volume's name ($rn_want) is the same after remount, read from the filesystem" sh -c 'test "$(diskutil info "$1" | sed -n "s/^ *Volume Name: *//p")" = "$2"' _ "$dev" "$rn_want"
  else notok "$tag: mounted again within 30 s"; fi
  if check "$tag: diskutil eject (the user's, no sudo)" da_eject "$disk" "$mp"; then
    check "$tag: the eject leaves no lklfuse" da_lklfuse_gone "$mp"
  fi
  cleanup_disk
}

# spec: tests/smoke-mavericks.sh part_runs -- ---- the smoke's own sections: DiskArbitration, the CLI's preferences, encrypted APFS ----
if part_runs smoke; then
# spec: tests/smoke-mavericks.sh header -- `diskutil listFilesystems` lists only formattable personalities, and phase 1 has no
#       format keys, so the six personalities are not listed there; that check returns with phase 2 (Erase)
check "the keychain keeper (linuxfs-agent) is running" pgrep -f "$P/libexec/linuxfs-agent"
check "no lklfuse runs as root before the disks" no_root_lklfuse
# spec: docs/DETAILS.md "Volume icon" -- the postinstall made each bundle's linuxfs.icns, root's and 0644; where it could not,
#       its line in install.log is recorded, not failed (those volumes show macFUSE's icon)
for b in ext4 ntfs btrfs xfs f2fs apfs; do
  vi=$(volicon_of "$b")
  if test -f "$vi"; then check "volume icon: macfuse_$b.fs has linuxfs.icns, root's and 0644" test "$(stat -f '%u %Lp' "$vi")" = "0 644"
  elif grep -F "could not make the volume icon $vi" /var/log/install.log > /dev/null 2>&1; then
    ok "volume icon: macfuse_$b.fs has no linuxfs.icns (recorded, not failed): $(grep -F "could not make the volume icon $vi" /var/log/install.log | tail -n 1)"
  else notok "volume icon: macfuse_$b.fs has no linuxfs.icns, and install.log has no postinstall line for it"; fi
done
[ -x "$AQUA" ] && ok "the guest has $AQUA for the console user's session" || notok "no $AQUA: the dialog, screenshot and keychain checks cannot run"
defaults delete dev.mavergreen.linuxfs 2> /dev/null
disk=

check "the mount daemon is loaded, its socket root's srw-rw-rw-" mountd_ready
# spec: tests/smoke-mavericks.sh header -- a raw image, and the same in a GPT wrapper (made on Linux with the filesystem's own partition type), for each filesystem; NTFS has NTFSTakeover on
defaults write dev.mavergreen.linuxfs NTFSTakeover -bool true
for c in ext4:ext4:rw btrfs:btrfs:rw xfs:XFS:rw f2fs:F2FS:rw ntfs:NTFS-linuxfs:rw apfs:APFS:rw; do
  fs=${c%%:*} rest=${c#*:} pers=${rest%%:*} kind=${rest#*:}
  if [ ! -f "$W/img/$fs.img" ] && ! gunzip -c "$IN/$fs.img.gz" > "$W/img/$fs.img" 2> /dev/null; then
    notok "$fs: no $IN/$fs.img.gz (a required image)"; continue
  fi
  # spec: tests/parity-test.sh da_cycle_raw_fresh -- afresh from IN, not W/img's, which phase 1 mounted and wrote (its .fseventsd, say)
  if gunzip -c "$IN/$fs.img.gz" > "$W/img/da-$fs.img"; then da_cycle "$fs" "$W/img/da-$fs.img" "$pers" "$kind" raw; else notok "$fs: cannot unpack $IN/$fs.img.gz"; fi
  if gunzip -c "$IN/gpt-$fs.img.gz" > "$W/gpt-$fs.img"; then da_cycle "$fs" "$W/gpt-$fs.img" "$pers" "$kind" GPT; else notok "$fs: cannot unpack $IN/gpt-$fs.img.gz"; fi
  rm -f "$W/gpt-$fs.img"
done
if gunzip -c "$IN/gpt-ext4-basic.img.gz" > "$W/gpt-ext4-basic.img"; then da_cycle ext4 "$W/gpt-ext4-basic.img" ext4 rw "GPT, basic-data type"
else notok "ext4: cannot unpack $IN/gpt-ext4-basic.img.gz"; fi
rm -f "$W/gpt-ext4-basic.img"
defaults delete dev.mavergreen.linuxfs NTFSTakeover
# spec: tools/fsrules.c fsrules_default_prefs -- APFSWrite off: DiskArbitration's APFS mount is read-only
defaults write dev.mavergreen.linuxfs APFSWrite -bool false
if gunzip -c "$IN/apfs.img.gz" > "$W/img/da-apfs-ro.img"; then da_cycle apfs "$W/img/da-apfs-ro.img" APFS ro "raw, APFSWrite off"; else notok "apfs: cannot unpack $IN/apfs.img.gz"; fi
rm -f "$W/img/da-apfs-ro.img"
defaults delete dev.mavergreen.linuxfs APFSWrite
# spec: tools/fsrules.h fsrules_access -- read-only by the volume, no preference set, through DiskArbitration (root's mount) and as an
#       image file (the user's); nothing on the image changes. IN's image is the reference: it is unpacked twice
ro_volume() {  # IMAGE-NAME FS PERSONALITY WHAT SAYS
  rv=$W/img/ro-$1.img
  if ! gunzip -c "$IN/$1.img.gz" > "$rv" || ! gunzip -c "$IN/$1.img.gz" > "$W/ro-was.img"; then notok "$2: cannot unpack $IN/$1.img.gz"; rm -f "$rv" "$W/ro-was.img"; return 1; fi
  da_cycle "$2" "$rv" "$3" ro "raw, $4"
  check "$2, $4: DiskArbitration's mount changed no byte of it" cmp "$W/ro-was.img" "$rv"
  rv_mp=$W/mnt/ro-$1; mkdir -p "$rv_mp"
  if check "$2, $4: linuxfs mount of the image file" bounded 1200 "$L" mount "$rv" "$rv_mp"; then
    check "$2, $4: and says why it is read-only ($5)" grep -q "$5" "$CK_LOG"
    check "$2, $4: it lists, and a write is refused" sh -c 'ls "$1" > /dev/null && ! ( echo x > "$1/c" ) 2> /dev/null && mount | grep -F " on $1 (" | grep -q read-only' _ "$rv_mp"
    check "$2, $4: linuxfs unmount, and lklfuse exits" unmount_and_wait "$rv" "$rv_mp"
  fi
  check "$2, $4: the image file's mount changed no byte of it" cmp "$W/ro-was.img" "$rv"
  rm -f "$rv" "$W/ro-was.img"
}
ro_volume apfs-dataless apfs APFS "dataless snapshots" "can only read this APFS volume"
ro_volume apfs-volro apfs APFS "an unknown read-only-compatible feature" "can only read this APFS volume"
# spec: tools/fs.c hibernated, cli/linuxfs hibernated -- an NTFS volume Windows is hibernated on, its dirty flag clear: read-only by both paths
#       and not a byte changed; one whose hiberfil.sys is zeroes or empty mounts read-write, and Linux checks them (the fsck job)
defaults write dev.mavergreen.linuxfs NTFSTakeover -bool true
ro_volume ntfs-hiber ntfs NTFS-linuxfs "Windows hibernated" "Windows hibernated or was not shut down"
# spec: tools/probe.c ntfs_log -- one Windows has not let go of, by its journal (restart pages of version 2.0, closed or in use): the same; one it let go of
#       (version 1.1) mounts read-write
for h in log2.0 log2.0-open; do ro_volume ntfs-$h ntfs NTFS-linuxfs "Windows has not let go, $h" "Windows did not let go of .*connect it to Windows and eject it"; done
for h in hiberzero hiberempty log1.1; do
  if gunzip -c "$IN/ntfs-$h.img.gz" > "$W/img/da-ntfs-$h.img"; then
    da_cycle ntfs "$W/img/da-ntfs-$h.img" NTFS-linuxfs rw "raw, $h"
    mkdir -p "$W/mnt/$h"
    if check "ntfs, $h: linuxfs mount of the image file" bounded 1200 "$L" mount "$W/img/da-ntfs-$h.img" "$W/mnt/$h"; then
      check "ntfs, $h: and it is read-write" sh -c 'echo x > "$1/cli-wrote" && test "$(cat "$1/cli-wrote")" = x' _ "$W/mnt/$h"
      check "ntfs, $h: linuxfs unmount, and lklfuse exits" unmount_and_wait "$W/img/da-ntfs-$h.img" "$W/mnt/$h"
    fi
  else notok "ntfs: cannot unpack $IN/ntfs-$h.img.gz"; fi
done
defaults delete dev.mavergreen.linuxfs NTFSTakeover

# spec: tests/parity-test.sh smoke_two_mounted -- one disk's two partitions mount side by side (tests/lib/twopart-images.sh's gpt2-ext4.img: ext4 "part
#       one" and "part two"): the attach mounts both within 30 s, each root's and served by its own _linuxfs lklfuse, each
#       read-write; the user's eject takes both and leaves no lklfuse. Before, the second was refused ("another mount of the
#       disk is under way", or "mounted already") and fell back to a mount of the user's own
two_mounted() {  # DISK: both partitions' mount points within 30 s, as tp_mp1 and tp_mp2; else what each was
  tm_i=0; while :; do
    tp_mp1= tp_mp2=
    test "$(info "${1}s1" Mounted)" != Yes || tp_mp1=$(info "${1}s1" "Mount Point")
    test "$(info "${1}s2" Mounted)" != Yes || tp_mp2=$(info "${1}s2" "Mount Point")
    test -z "$tp_mp1" || test -z "$tp_mp2" || { echo "${1}s1 at $tp_mp1, ${1}s2 at $tp_mp2"; return 0; }
    tm_i=$((tm_i + 1)); test $tm_i -le 30 || { echo "after 30 s: ${1}s1 at ${tp_mp1:-nothing}, ${1}s2 at ${tp_mp2:-nothing}"; return 1; }
    sleep 1
  done
}
tp_gone() {  # PID MP: after the eject, PID (MP's lklfuse) gone within 30 s and MP unmounted
  test -z "$1" || bounded 300 pid_gone "$1" || { echo "lklfuse $1 still runs"; return 1; }
  ! mount | grep -qF " on $2 (" || { echo "$2 is still mounted"; return 1; }
}
tp_img=$W/gpt2-ext4.img
if gunzip -c "$IN/gpt2-ext4.img.gz" > "$tp_img"; then
  pos=$(log_pos)
  if ! da_attach "$tp_img"; then notok "two partitions: hdiutil attach"; disk=$(image_disk "$tp_img"); cleanup_disk
  elif check "two partitions: both of $disk's mounted within 30 s (side by side)" two_mounted "$disk"; then
    for s in 1 2; do
      eval "tp_mp=\$tp_mp$s"; tp_dev=${disk}s$s
      check "two partitions: $tp_dev, root's mount (no fallback to the user's own) with fsname=$tp_dev" bounded 300 da_root_mount "$tp_mp" "$tp_dev" ext4 "$pos"
      check "two partitions: $tp_dev, served by a _linuxfs lklfuse; none as root" bounded 300 da_served "$tp_mp"
      check "two partitions: $tp_dev, reads and writes work" rw_works "$tp_mp"
    done
    check "two partitions: no mount_macfuse or libfuse mount failure in system.log since the attach" bounded 300 no_mount_failed "$pos"
    tp_p2=$(root_lklfuse_of "$tp_mp2")
    if check "two partitions: diskutil eject (the user's, no sudo) takes both" da_eject "$disk" "$tp_mp1"; then
      check "two partitions: the eject leaves no lklfuse on $tp_mp1" da_lklfuse_gone "$tp_mp1"
      check "two partitions: nor on $tp_mp2, which is unmounted" tp_gone "$tp_p2" "$tp_mp2"
    fi
  fi
  cleanup_disk
else notok "two partitions: cannot unpack $IN/gpt2-ext4.img.gz"; fi
rm -f "$tp_img"

# spec: patches/lkl/0019-lklfuse-darwin-image-lock.patch -- one image is never served by two lklfuse writers, in either order: an image hdiutil attached (its volume
#       root's mount) is refused by linuxfs mount IMAGE, which says where it is attached; an image linuxfs mount serves (lklfuse's
#       exclusive flock on it, patches/lkl/0019) is refused by hdiutil attach, which diskimages-helper takes a flock for. No retries
i1_img=$W/i1-ext4.img i1_mp=$W/mnt/i1
i1_refused() {  # linuxfs mount IMAGE of the attached image: exit 1, "already attached as", nothing mounted at i1_mp, no lklfuse on it
  i1_o=$(bounded 600 "$L" mount "$i1_img" "$i1_mp" 2>&1); i1_rc=$?
  echo "linuxfs mount: exit $i1_rc: $i1_o"
  test "$i1_rc" -ne 0 && printf '%s\n' "$i1_o" | grep -q "already attached as $disk" || return 1
  ! mount | grep -qF " on $i1_mp (" && test -z "$(lklfuse_on "$i1_mp")"
}
i1_attach_refused() {  # hdiutil attach of the image linuxfs mount serves: fails, and nothing is attached from it
  i1_o=$(bounded 600 hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage "$i1_img" 2>&1); i1_rc=$?
  echo "hdiutil attach: exit $i1_rc: $i1_o"
  i1_d=$(image_disk "$i1_img")
  test -z "$i1_d" || { echo "attached as $i1_d"; disk=$i1_d; return 1; }
  test "$i1_rc" -ne 0
}
mkdir -p "$i1_mp"
if gunzip -c "$IN/ext4.img.gz" > "$i1_img"; then
  if ! da_attach "$i1_img"; then notok "one writer: hdiutil attach"; disk=$(image_disk "$i1_img"); cleanup_disk
  elif da_wait 300; then
    check "one writer: linuxfs mount of the image attached as $disk (mounted at $mp) is refused, and says so" i1_refused
    i1_amp=$mp
    check "one writer: diskutil eject (the user's)" da_eject "$disk" "$i1_amp" && check "one writer: the eject leaves no lklfuse" da_lklfuse_gone "$i1_amp"
  else notok "one writer: mounted by DiskArbitration within 30 s"; fi
  cleanup_disk
  if check "one writer: linuxfs mount of the image" bounded 600 "$L" mount "$i1_img" "$i1_mp"; then
    check "one writer: hdiutil attach of the image linuxfs mount serves fails, and attaches nothing" i1_attach_refused
    cleanup_disk
    settle "$i1_mp" > /dev/null; check "one writer: linuxfs unmount" bounded 600 "$L" unmount "$i1_mp"
  fi
else notok "one writer: cannot unpack $IN/ext4.img.gz"; fi
rm -f "$i1_img"

# spec: tests/lib/check-xattrs.sh header -- item 7 on disk: tests/lib/xattr-images.sh's four ext4
#       images, each holding a file f whose Finder Info and tag are in one Mac-xattr scheme (ours, netatalk's, Samba vfs_fruit's;
#       the mixed one f, o and s, one each), mounted by an attach (DiskArbitration, root's mount); on each f (and the mixed one's o, s
#       and a file new it makes) Finder sets a label and xattr -wx the tag Parity (census_tag_plist), read back on the Mac. Unpacked
#       into W/img, so finish returns each as OUT/ext4-xa-*.img.gz, where the fsck job's check-xattrs.sh finds each in its scheme
xa_label() { bounded 300 "$AQUA" osascript -e "tell application \"Finder\" to set label index of (POSIX file \"$1\" as alias) to 2"; }  # FILE
xa_reads() {  # FILE: on the Mac, its Finder Info has a label (byte 9's colour bits, 0x0E) and its tag is census_tag_plist's
  xr_fi=$(xattr -px com.apple.FinderInfo "$1" 2>&1 | tr -d ' \n' | tr A-F a-f) xr_t=$(xattr -px com.apple.metadata:_kMDItemUserTags "$1" 2>&1 | tr -d ' \n' | tr A-F a-f)
  echo "com.apple.FinderInfo: $xr_fi; com.apple.metadata:_kMDItemUserTags: $xr_t"
  test "${#xr_fi}" -eq 64 && test -z "$(printf '%s' "$xr_fi" | tr -d 0-9a-f)" || return 1
  test $((0x$(printf '%s' "$xr_fi" | cut -c 19-20) & 14)) -ne 0 && test "$xr_t" = "$census_tag_plist"
}
xa_case() {  # SCHEME FILE...: W/img/ext4-xa-SCHEME.img attached and mounted; each FILE labelled, tagged and read back; ejected
  xc_s=$1 xc_img=$W/img/ext4-xa-$1.img; shift
  if ! da_attach "$xc_img"; then notok "xattr images: $xc_s: hdiutil attach"; disk=$(image_disk "$xc_img"); cleanup_disk; return 1; fi
  if ! da_wait 300; then notok "xattr images: $xc_s: mounted by DiskArbitration within 30 s"; cleanup_disk; return 1; fi
  ok "xattr images: $xc_s: $dev mounted at $mp"
  for xc_f; do
    if test "$xc_f" = new; then
      if echo new > "$mp/new"; then ok "xattr images: $xc_s: a new file, new, made"; else notok "xattr images: $xc_s: a new file, new, made"; fi
    fi
    check "xattr images: $xc_s: Finder gives $xc_f a label" xa_label "$mp/$xc_f"
    check "xattr images: $xc_s: $xc_f gets the tag Parity (xattr -wx)" xattr -wx com.apple.metadata:_kMDItemUserTags "$census_tag_plist" "$mp/$xc_f"
    check "xattr images: $xc_s: $xc_f reads back its label and its tag on the Mac" xa_reads "$mp/$xc_f"
  done
  if check "xattr images: $xc_s: diskutil eject (the user's, no sudo)" da_eject "$disk" "$mp"; then
    check "xattr images: $xc_s: the eject leaves no lklfuse" da_lklfuse_gone "$mp"
  fi
  cleanup_disk
}
if test -n "$parity_lib"; then
for xa in ours netatalk fruit mixed; do
  case $xa in mixed) xa_files="f o s new" ;; *) xa_files=f ;; esac
  if gunzip -c "$IN/ext4-xa-$xa.img.gz" > "$W/img/ext4-xa-$xa.img"; then xa_case "$xa" $xa_files
  else notok "xattr images: no $IN/ext4-xa-$xa.img.gz (tests/lib/xattr-images.sh's)"; rm -f "$W/img/ext4-xa-$xa.img"; fi
done
else notok "xattr images: no $tests_dir/lib/parity.sh, so no census_tag_plist to tag with"; fi

# spec: tests/smoke-mavericks.sh header -- NTFSTakeover off: Apple's own ntfs mounts it
defaults write dev.mavergreen.linuxfs NTFSTakeover -bool false
if da_attach "$W/img/ntfs.img"; then
  if da_wait 300; then
    check "ntfs, NTFSTakeover off: the Mac's own ntfs mounted it" sh -c 'mount | grep -F " on $1 (" | grep -q "(ntfs"' _ "$mp"
  else notok "ntfs, NTFSTakeover off: mounted within 30 s"; fi
else notok "ntfs, NTFSTakeover off: hdiutil attach"; disk=$(image_disk "$W/img/ntfs.img"); fi
cleanup_disk
defaults delete dev.mavergreen.linuxfs NTFSTakeover

# spec: tests/smoke-mavericks.sh header -- linuxfs ignore: an /etc/fstab noauto entry keeps one volume from mounting by itself
#       (ext4 by its device, so by UUID; NTFS, which has no UUID, by its label): a plain attach mounts nothing (hdiutil fails
#       with no mountable file systems), DiskArbitration never runs the mount program for it, and no "not readable" dialog
#       shows (screenshot); diskutil mount over ssh mounts it; after linuxfs unignore a plain attach mounts it again
noauto_cycle() {  # TAG IMAGE device|label|spaced LABEL FS
  tag=$1 img=$2 how=$3 lab=$4 fs=$5
  if ! da_attach_nomount "$img"; then notok "$tag: hdiutil attach -nomount"; disk=$(image_disk "$img"); cleanup_disk; return 1; fi
  if [ "$how" = spaced ]; then
    # spec: tools/fstab.c -- the entry the helper writes for a label with a space (\040, as fstab spells it), written here by hand
    #       because linuxfs ignore names an ext4 volume by its UUID: DiskArbitration must read \040 as the space and skip the volume
    check "$tag: an /etc/fstab noauto entry for LABEL=my\\040data" sudo -n sh -c 'printf "%s\n" "$1" >> /etc/fstab' _ 'LABEL=my\040data none macfuse_ext4 rw,noauto # linuxfs'
  else
    if [ "$how" = device ]; then arg=$disk; else arg=$lab; fi
    check "$tag: linuxfs ignore $arg" bounded 600 "$L" ignore "$arg"
  fi
  echo "# $tag: linuxfs ignore lists: $(bounded 600 "$L" ignore | tr '\n' '|')"
  check "$tag: /etc/fstab has linuxfs's noauto entry" sh -c 'grep -q " rw,noauto # linuxfs\$" /etc/fstab'
  # spec: tools/fstab.c -- item 2: the entry names the bundle, macfuse_$fs, as its type (spaced: the smoke wrote it, so
  #       this only confirms the hand-written line; the other cases test what linuxfs ignore writes)
  if test "$how" = spaced; then whose="the smoke's hand-written entry"; else whose="linuxfs ignore's entry"; fi
  check "$tag: $whose has type macfuse_$fs" awk -v t="macfuse_$fs" '$3 == t && / rw,noauto # linuxfs$/ { f = 1 } END { exit !f }' /etc/fstab
  cleanup_disk
  log0=$(wc -l < /var/log/system.log 2> /dev/null | tr -d ' ')
  out=$(bounded 600 hdiutil attach -imagekey diskimage-class=CRawDiskImage "$img" 2>&1); rc=$?
  bounded 600 "$AQUA" screencapture -x "$OUT/noauto-$tag.png" > /dev/null 2>&1 && ok "$tag: screenshot noauto-$tag.png (read it for a 'not readable' dialog)" || notok "$tag: screencapture"
  disk=$(image_disk "$img"); disks=$disk
  mounted=
  for d in $(printf '%s\n' "$out" | awk '/^\/dev\/disk/ { print $1 }') $disk; do [ "$(info "$d" Mounted)" != Yes ] || mounted=$d; done
  if [ -z "$mounted" ]; then ok "$tag: a plain attach mounted nothing (exit $rc: $(printf '%s' "$out" | tr '\n' ' '))"
  else notok "$tag: a plain attach mounted $mounted"; fi
  sleep 3
  # spec: tests/smoke-mavericks.sh header -- diagnostics only: DiskArbitration's view of this attach, whatever happened (the
  #       UUID it knows the volume by, from the util's -k; its and the util's lines since the attach)
  echo "# $tag: diskutil info $disk: $(diskutil info "$disk" 2>&1 | grep -i uuid | tr -s ' ' | tr '\n' '|')"
  tail -n +"$((${log0:-0} + 1))" /var/log/system.log 2> /dev/null | grep 'diskarbitrationd\|linuxfs-fs' | sed "s/^/# $tag: /"
  # spec: tests/smoke-mavericks.sh header -- anchored: system.log is readable and shows DiskArbitration probing the volume
  #       (linuxfs-fs's "claimed", from util -p) since log0, so the absence of linuxfs-mount after it means something
  if [ -r /var/log/system.log ] && [ -n "$log0" ] && tail -n +"$((log0 + 1))" /var/log/system.log | grep "linuxfs-fs" | grep -q "claimed"; then
    ok "$tag: DiskArbitration probed it (a linuxfs-fs claimed line in system.log since the attach)"
    check "$tag: DiskArbitration never ran the mount program for it (no linuxfs-mount in system.log)" sh -c '! tail -n +"$1" /var/log/system.log | grep -q "linuxfs-mount"' _ "$((log0 + 1))"
  else notok "$tag: system.log readable, with a linuxfs-fs claimed line since the attach (so the mount program's absence can be read)"; fi
  cleanup_disk
  if da_attach_nomount "$img"; then
    check "$tag: diskutil mount over ssh mounts it" bounded 600 diskutil mount "$disk"
    if da_wait 100; then ok "$tag: mounted at $mp by diskutil mount, the noauto entry notwithstanding"
      check "$tag: mount shows it as macfuse_$fs" mount_type_is "$mp" "macfuse_$fs"
    else notok "$tag: mounted within 10 s of diskutil mount"; tail -n 30 /var/log/system.log 2> /dev/null | grep 'linuxfs\|diskarbitrationd' | sed 's/^/# /'; fi
    [ "$how" != device ] || check "$tag: linuxfs unignore $disk" bounded 600 "$L" unignore "$disk"
  else notok "$tag: hdiutil attach -nomount, again"; disk=$(image_disk "$img"); fi
  case $how in label|spaced) check "$tag: linuxfs unignore $lab" bounded 600 "$L" unignore "$lab" ;; esac
  cleanup_disk
  check "$tag: /etc/fstab has no linuxfs entry left" sh -c '! grep -q "# linuxfs\$" /etc/fstab 2> /dev/null'
  if da_attach "$img"; then
    if da_wait 300; then ok "$tag: after unignore, a plain attach mounts it at $mp"
    else notok "$tag: after unignore, mounted by a plain attach within 30 s"; fi
  else notok "$tag: after unignore, hdiutil attach"; disk=$(image_disk "$img"); fi
  cleanup_disk
}
# spec: tests/smoke-mavericks.sh header -- an entry a failed step left is taken away (by the device: a UUID= entry has no label)
noauto_leftover() {  # IMAGE
  grep -q "# linuxfs\$" /etc/fstab 2> /dev/null || return 0
  echo "# a linuxfs entry was left in /etc/fstab: $(grep '# linuxfs$' /etc/fstab | tr '\n' '|')"
  if da_attach_nomount "$1"; then bounded 600 "$L" unignore "$disk" > /dev/null 2>&1; fi
  cleanup_disk
  # spec: tests/smoke-mavericks.sh header -- the by-hand entry of the label-with-a-space case, if unignore did not take it away
  if grep -q "# linuxfs\$" /etc/fstab 2> /dev/null; then sudo -n sed -i '' '/# linuxfs$/d' /etc/fstab 2> /dev/null; fi
}
if cp "$W/img/ext4.img" "$W/img/da-ext4-noauto.img"; then
  noauto_cycle "ignore ext4 by device" "$W/img/da-ext4-noauto.img" device "my data" ext4
  noauto_leftover "$W/img/da-ext4-noauto.img"
else notok "ignore ext4 by device: cannot copy ext4.img"; fi
if cp "$W/img/ext4.img" "$W/img/da-ext4-space.img"; then
  noauto_cycle "ignore ext4 by a label with a space" "$W/img/da-ext4-space.img" spaced "my data" ext4
  noauto_leftover "$W/img/da-ext4-space.img"
else notok "ignore ext4 by a label with a space: cannot copy ext4.img"; fi
defaults write dev.mavergreen.linuxfs NTFSTakeover -bool true
if cp "$W/img/ntfs.img" "$W/img/da-ntfs-noauto.img"; then
  noauto_cycle "ignore ntfs by label" "$W/img/da-ntfs-noauto.img" label Windows ntfs
  bounded 600 "$L" unignore Windows > /dev/null 2>&1
else notok "ignore ntfs by label: cannot copy ntfs.img"; fi
defaults delete dev.mavergreen.linuxfs NTFSTakeover

# spec: tests/smoke-mavericks.sh header -- root reads the console user's plist (the seteuid/setgroups drop): ReadOnly in the user's plist, ext4 mounts read-only
"$L" prefs ReadOnly on
if cp "$W/img/ext4.img" "$W/img/da-ext4-ro.img" && da_attach "$W/img/da-ext4-ro.img"; then
  if da_wait 300; then
    check "ReadOnly in the user's plist reaches the root mount program: mounted read-only" sh -c 'mount | grep -F " on $1 (" | grep -q "read-only" && ! ( echo x > "$1/c" ) 2> /dev/null' _ "$mp"
  else notok "ReadOnly on: mounted within 30 s"; fi
else notok "ReadOnly on: copy and attach the ext4 image"; disk=$(image_disk "$W/img/da-ext4-ro.img"); fi
cleanup_disk
"$L" prefs ReadOnly off

# spec: docs/DETAILS.md Ownership -- item 6, "Ignore ownership" off: an /etc/fstab rw,owners line makes DiskArbitration pass owners,
#       so the volume shows Linux's own ids (ls -ln: Linux root's 0 0, not the user's ids as the mapping shows them, nor 99),
#       the kernel refuses the user's write to Linux root's 0644 file (default_permissions), and what the user makes is the
#       user's, in its folder's group (lklfuse -o owner=caller), as on HFS+; the line is taken away after (and by finish, if a step failed)
# spec: tests/lib/owners-fstab.sh -- the line on its own line even when /etc/fstab ends without a newline; taken away alone
. "$tests_dir/lib/owners-fstab.sh"
OWNERS_TAG="# linuxfs-smoke-owners"
owners_line_gone() { owners_fstab_gone /etc/fstab "$OWNERS_TAG"; }
owners_case() {
  oimg=$W/img/da-ext4-owners.img om=$W/mnt/owners-prep
  cp "$W/img/ext4.img" "$oimg" && mkdir -p "$om" || { notok "owners: cannot copy ext4.img"; return 1; }
  # spec: docs/DETAILS.md "Ownership" -- made through the user's own mount (noowners' mapping: what it makes is Linux root's, owner=root, and chmod passes)
  check "owners: linuxfs mount of the image, to prepare it" bounded 600 "$L" mount "$oimg" "$om"
  check "owners: rootfile (0644) and shared (1777) made, both Linux root's" sh -c 'echo root > "$1/rootfile" && chmod 644 "$1/rootfile" && mkdir "$1/shared" && chmod 1777 "$1/shared"' _ "$om"
  check "owners: unmounted, and lklfuse exits" unmount_and_wait "$oimg" "$om"
  if ! da_attach_nomount "$oimg"; then notok "owners: hdiutil attach -nomount"; disk=$(image_disk "$oimg"); cleanup_disk; return 1; fi
  ouuid=$(info "$disk" "Volume UUID") odisk=$disk
  cleanup_disk
  if test -z "$ouuid"; then notok "owners: diskutil info $odisk gives a Volume UUID"; return 1; fi
  check "owners: an /etc/fstab line UUID=$ouuid none macfuse_ext4 rw,owners" owners_fstab_add /etc/fstab "UUID=$ouuid none macfuse_ext4 rw,owners $OWNERS_TAG"
  pos=$(log_pos)
  if da_attach "$oimg" && da_wait 300; then
    ok "owners: a plain attach mounts it at $mp"
    check "owners: served by a _linuxfs lklfuse mapping no ids, root's mount_macfuse -o with default_permissions" bounded 300 da_served "$mp" owners "$pos"
    echo "# owners: ls -ln: $(ls -ln "$mp" 2>&1 | tr '\n' '|')"
    check "owners: ls -ln shows Linux's ids: rootfile is 0 0 (not $(id -u) $(id -g), nor 99)" sh -c 'ls -ln "$1" | awk '"'"'$NF == "rootfile" { print $3, $4 }'"'"' | grep -qx "0 0"' _ "$mp"
    check "owners: the kernel refuses the user's write to Linux root's 0644 rootfile" sh -c '! ( echo x >> "$1/rootfile" ) 2> /dev/null && [ "$(cat "$1/rootfile")" = root ]' _ "$mp"
    check "owners: a file the user makes in shared is the user's ($(id -u)), in shared's group (0), as on HFS+" sh -c 'echo mine > "$1/shared/mine" && s=$(stat -f %u:%g "$1/shared/mine") && echo "$s" && [ "$s" = "$(id -u):$(stat -f %g "$1/shared")" ] && [ "$s" = "$(id -u):0" ]' _ "$mp"
  else notok "owners: a plain attach mounts it within 30 s"; disk=${disk:-$(image_disk "$oimg")}; fi
  cleanup_disk
  check "owners: /etc/fstab's owners line taken away" owners_line_gone
}
owners_case

# spec: tests/smoke-mavericks.sh header -- a control character or a slash in the label gets a safe /Volumes name
for c in slash ctl; do
  if [ ! -f "$W/img/ext4-$c.img" ] && ! gunzip -c "$IN/ext4-$c.img.gz" > "$W/img/ext4-$c.img" 2> /dev/null; then
    n=$((n + 1)); echo "ok $n - # SKIP label $c: no ext4-$c.img.gz (the image tools made no such label)"; continue
  fi
  if da_attach "$W/img/ext4-$c.img"; then
    if da_wait 300; then
      check "label $c: the volume's name is one safe component under /Volumes (mounted at $mp)" sh -c 'case $1 in /Volumes/*/*) exit 1 ;; /Volumes/?*) ;; *) exit 1 ;; esac; [ -z "$(printf "%s" "$1" | LC_ALL=C tr -d "[:print:]")" ]' _ "$mp"
    else notok "label $c: mounted within 30 s"; fi
  else notok "label $c: hdiutil attach"; disk=$(image_disk "$W/img/ext4-$c.img"); fi
  cleanup_disk
done

# spec: tests/smoke-mavericks.sh header -- the encrypted APFS fixture (password linuxfs-test), in its GPT wrapper (the keychain wants the partition's UUID)
if gunzip -c "$IN/gpt-enc.img.gz" > "$W/gpt-enc.img"; then
  # platform: 10.9 hdiutil attach blocks until the mount program returns, and the dialog takes up to 120 s, so the plain attach waits on the mount program's dialog, so it runs in the background while the screenshot is taken
  hdiutil attach -imagekey diskimage-class=CRawDiskImage "$W/gpt-enc.img" > "$W/enc-attach.out" 2>&1 &
  ap=$!
  sleep 5
  bounded 600 "$AQUA" screencapture -x "$OUT/apfs-dialog.png" > /dev/null 2>&1 && ok "encrypted apfs: screenshot apfs-dialog.png 5 s after the attach (the mount program's password dialog)" || notok "encrypted apfs: screencapture"
  echo "# the dialog's process, if any: $(ps -axww -o user=,pid=,command= | grep -i 'UserNotificationCenter\|CFUserNotification' | grep -v grep | tr '\n' '|')"
  check "encrypted apfs: the mount program is waiting on its dialog" pgrep -f mount_macfuse_apfs
  disk=$(image_disk "$W/gpt-enc.img")
  disks="$disk $(diskutil list "$disk" 2> /dev/null | awk '{ print $NF }' | grep -E '^disk[0-9]+s[0-9]+$' | sed 's|^|/dev/|' | tr '\n' ' ')"
  # spec: tools/fs.c DIALOG_SECONDS -- the dialog times out after 120 s: exit 4, no mount
  i=5; while kill -0 "$ap" 2> /dev/null && [ $i -lt 170 ]; do i=$((i + 1)); sleep 1; done
  if kill -0 "$ap" 2> /dev/null; then notok "encrypted apfs: the attach was still waiting after 170 s"; kill "$ap" 2> /dev/null
  else ok "encrypted apfs: the attach finished after about ${i} s ($(tr '\n' ' ' < "$W/enc-attach.out"))"; fi
  check "encrypted apfs: the dialog's timeout ended the mount program" sh -c '! pgrep -f mount_macfuse_apfs > /dev/null'
  check "encrypted apfs: and left nothing mounted (exit 4, no mount)" sh -c 'for d in $1; do [ "$(diskutil info "$d" 2>/dev/null | sed -n "s/^ *Mounted: *//p")" != Yes ] || exit 1; done' _ "$disks"
  echo "# system.log, linuxfs lines:"; grep -i 'linuxfs' /var/log/system.log 2> /dev/null | tail -n 8 | sed 's/^/# /'
  cleanup_disk
  # platform: 10.9 hdiutil detaches the image when the plain attach fails, so it is attached again with -nomount and the password offered to its partition
  if da_attach_nomount "$W/gpt-enc.img"; then
    enc_part=${disk}s1
    check "encrypted apfs: linuxfs mount --password-stdin mounts it read-only, through the keeper's --offer" sh -c 'printf linuxfs-test | "$1" mount --password-stdin "$2"' _ "$L" "$enc_part"
    if disks=$enc_part da_wait 100; then
      check "encrypted apfs: it is mounted read-only at $mp" sh -c 'mount | grep -F " on $1 (" | grep -q "read-only"' _ "$mp"
      check "encrypted apfs: no lklfuse runs as root" no_root_lklfuse
    else notok "encrypted apfs: mounted after --password-stdin"; fi
  else notok "encrypted apfs: attach -nomount"; disk=$(image_disk "$W/gpt-enc.img"); fi
  cleanup_disk
  # spec: tools/agent.c -- the keeper's item: service dev.mavergreen.linuxfs, account the partition's UUID, in the login keychain
  # platform: through guest-macosx-aqua the login keychain is locked ("User interaction is not allowed"); the account's password
  #           is the one mavericks-vm's guest-aqua.sh made and put in /etc/kcpassword, which root can decode
  # platform: 10.9 sudo logs COMMAND= to system.log, so root opens /etc/kcpassword itself (an ssh shell cannot); the password is never on an argv, in the log or in OUT
  kcpw=$(sudo -n perl -e 'open(F, "<", "/etc/kcpassword") or exit 1; binmode F; local $/; my $d = <F>; my @k = (0x7D,0x89,0x52,0x23,0xD2,0xBC,0xDD,0xEA,0xA3,0xB9,0x1F); my $o = ""; for my $i (0 .. length($d) - 1) { my $c = ord(substr($d, $i, 1)) ^ $k[$i % 11]; last if $c == 0; $o .= chr($c); } print $o;' 2> /dev/null)
  kc_ok=
  # spec: tests/smoke-mavericks.sh header -- the unlock goes to `security -i` on stdin through the aqua helper (sudo -E keeps stdin), from a 0600 file
  #       removed at once; sudo's COMMAND= lines in system.log never carry the password
  if [ -n "$kcpw" ] && ( umask 077; printf 'unlock-keychain -p %s %s\n' "$kcpw" "$HOME/Library/Keychains/login.keychain" > "$W/kc.in" ) &&
     KCIN=$W/kc.in bounded 600 sh -c 'exec "$@" < "$KCIN"' _ "$AQUA" security -i > "$W/kc-unlock.log" 2>&1; then
    rm -f "$W/kc.in"
    ok "encrypted apfs: the login keychain is unlocked in the console session"
    if bounded 600 "$AQUA" security add-generic-password -U -s dev.mavergreen.linuxfs -a "$UUID_PART" -w linuxfs-test -T "$P/libexec/linuxfs-agent" login.keychain > "$W/kc-add.log" 2>&1; then
      ok "encrypted apfs: the password goes into the login keychain"; kc_ok=1
    else notok "encrypted apfs: the password goes into the login keychain"; sed 's/^/# /' "$W/kc-add.log"; fi
  else
    rm -f "$W/kc.in"
    n=$((n + 1)); echo "ok $n - # SKIP the keychain checks: the login keychain cannot be unlocked through the harness ($(KCPW=$kcpw awk 'length(ENVIRON["KCPW"]) == 0 || index($0, ENVIRON["KCPW"]) == 0' "$W/kc-unlock.log" 2> /dev/null | tr '\n' ' '))"
  fi
  kcpw=
  if [ -n "$kc_ok" ]; then
    if da_attach "$W/gpt-enc.img"; then
      if da_wait 300; then
        ok "encrypted apfs: a plain attach mounts it at $mp with the keychain's password"
        bounded 600 "$AQUA" screencapture -x "$OUT/apfs-keychain.png" > /dev/null 2>&1
        check "encrypted apfs: no mount program is left waiting on a dialog" sh -c '! pgrep -f mount_macfuse_apfs > /dev/null'
      else notok "encrypted apfs: mounted within 30 s from the keychain, with no dialog"; fi
    else notok "encrypted apfs: attach again"; disk=$(image_disk "$W/gpt-enc.img"); fi
    cleanup_disk
  fi
  bounded 600 "$AQUA" security delete-generic-password -s dev.mavergreen.linuxfs -a "$UUID_PART" > /dev/null 2>&1
else notok "encrypted apfs: unpack the fixture"; fi
rm -f "$W/gpt-enc.img"
check "the keychain keeper is still running" pgrep -f "$P/libexec/linuxfs-agent"
check "no lklfuse runs as root, after everything" no_root_lklfuse
fi  # part_runs smoke

# spec: tests/lib/parity.sh parity_census_all -- the HFS+ parity census: each behaviour on an HFS+ control and on linuxfs
#       volumes, recorded into OUT/parity (items 1, 4, 5, 6 and 7 checked; item 3 and later. recorded), with its
#       screenshots in OUT; before the before-login section, which must stay last. A census part runs its part alone
if part_runs census; then
if test -n "$parity_lib"; then
  # spec: tests/smoke-mavericks.sh header -- a census part's guest ran none of the smoke's sections, so what the census reads from them is made here:
  #   the plist as the DiskArbitration section leaves it, APFS's image (census_finder, trash/tags/case), and for part a item 1's own ext4 image,
  #   fresh from IN as the DiskArbitration section unpacks its da-ext4 (a census_unicode with none says why: not ok)
  if test "$smoke_part" != all; then
    defaults delete dev.mavergreen.linuxfs 2> /dev/null
    gunzip -c "$IN/apfs.img.gz" > "$W/img/apfs.img" || { rm -f "$W/img/apfs.img"; notok "apfs: cannot unpack $IN/apfs.img.gz, so census_finder and trash/tags/case skip APFS"; }
  fi
  if test "$smoke_part" = census-a; then
    PARITY_UNICODE_EXT4=census-ext4
    gunzip -c "$IN/ext4.img.gz" > "$W/img/census-ext4.img" || rm -f "$W/img/census-ext4.img"
  fi
  # spec: tests/parity-test.sh smoke_stall_off -- item 3's loop is done with (CI ran it, 50
  #       iterations of each loop on each volume), so census_stall runs nothing
  PARITY_STALL_N=0
  # spec: tests/lib/parity.sh census_names_bar -- item 1: every linuxfs census mount runs the names mode this macFUSE means
  if macfuse_at_least 5 5 0 5; then PARITY_NAMES_WANT=exact; else PARITY_NAMES_WANT=scanning; fi
  # spec: tests/lib/parity.sh census_busy -- the HFS+ control carries the custom volume icon linuxfs serves,
  #       each bundle's linuxfs.icns (%s standing for the fs)
  PARITY_VOLICON_OF=$(volicon_of %s)
  parity_census_part "${smoke_part#census-}"
  check "no lklfuse runs as root, after the census" no_root_lklfuse
else notok "no $tests_dir/lib/parity.sh: the census cannot run"; fi
fi  # part_runs census

# spec: tests/smoke-mavericks.sh part_runs -- ---- the smoke's own sections: non-admin, then before login, last ----
if part_runs smoke; then
# spec: tests/smoke-mavericks.sh nonadmin_make -- item 5: a user outside macFUSE's admin_group mounts without SHARE_OPT. Its
#       bounds: sudo -n true 10 s, dscl -read and -list 10 each, made 60, the mount 60, ps 10, the unmount 60 and its
#       lklfuse 30, removed 30 and dscl -read 10: 290 s, 5 min at most (tests/lib/parity.sh PARITY_CENSUS_MIN counts it)
if bounded 100 sudo -n true 2> /dev/null; then
  share=$(share_opt_of "$L")
  check "non-admin: the installed CLI names its SHARE_OPT (${share:-none})" test -n "$share"
  nalog=$(wc -l < /var/log/system.log 2> /dev/null | tr -d ' ')
  if check "non-admin: $NA made with dscl, hidden, in staff alone" nonadmin_make "$W/img/ext4.img"; then
    check "non-admin: macFUSE's allow_other is off and $NA is outside its admin_group" nonadmin_unshared
    if check "non-admin: as $NA, linuxfs mount of an ext4 image mounts" bounded 600 sudo -n -H -u "$NA" "$L" mount "$NAH/ext4.img" "$NAH/mnt"; then
      check "non-admin: its lklfuse runs as $NA, its -o without ${share:-SHARE_OPT}" no_share_opt "$na_uid" "$NAH/mnt" "$share"
      echo "# non-admin: system.log's Operation not permitted lines naming $NAH/mnt since: $(tail -n +"$((${nalog:-0} + 1))" /var/log/system.log 2> /dev/null | grep 'Operation not permitted' | grep -cF "$NAH/mnt")"
      check "non-admin: its volume unmounted once by sudo -n diskutil unmount (DiskArbitration may refuse $NA itself), and its lklfuse exits" nonadmin_unmount
    fi
  fi
  check "non-admin: $NA removed" nonadmin_remove
else notok "non-admin: no sudo, so $NA cannot be made"; fi

# spec: tests/smoke-mavericks.sh header -- ---- before login: nobody at the console, ssh the only way in. Then the user returns ----
# platform: CI 52084871419 asis, sh debug/user-return.sh asis -- restored autoLoginUser, restarted loginwindow, guest-macosx-aqua --check passed 5/5
login_ready() {
  until [ "$(console)" = "$me" ] && "$AQUA" --check; do sleep 1; done
}
return_to_desktop() {
  [ "$(console)" = root ] && sudo -n killall loginwindow && bounded 900 login_ready
}
# spec: tools/fs.c MACFUSE_FD_MOUNTPOINT_SINCE -- only an older installed version with a logged refusal has no mount to survive login
login_needs_mount() {
  case $1 in
    *"is before"*) macfuse_at_least 5 5 0 2 || ! macfuse_at_least 0 0 0 0 ;;
    *) return 0 ;;
  esac
}
login_same_mount() {  # DEV MP PID
  case $3 in ''|*[!0-9]*) return 1 ;; esac
  mount | awk -v d="$1" -v m="$2" '
    index($0, " on " m " (") { paths++ }
    $1 == d { n++; if (index($0, d " on " m " (macfuse_ext4,") == 1) found++ }
    END { exit !(n == 1 && paths == 1 && found == 1) }' &&
    test "$(root_lklfuse_of "$2")" = "$3"
}
login_attach() {
  out=$(bounded 3000 sudo -n hdiutil attach -imagekey diskimage-class=CRawDiskImage "$W/img/login-ext4.img" 2>&1) ||
    notok "before login: attach login-ext4.img ($out)"
  disks=$(printf '%s\n' "$out" | awk '/^\/dev\/disk/ { print $1 }' | tr '\n' ' '); disk=${disks%% *}
}
LW=/Library/Preferences/com.apple.loginwindow
AD=/Library/Preferences/SystemConfiguration/autodiskmount
me=$(id -un)
console() { stat -f %Su /dev/console; }
oldauto=$(sudo -n defaults read "$LW" autoLoginUser 2> /dev/null) olddisks=$(sudo -n defaults read "$AD" AutomountDisksWithoutUserLogin 2> /dev/null)
restore_login() {
  login_restored=1
  if [ -n "$oldauto" ]; then
    sudo -n defaults write "$LW" autoLoginUser "$oldauto" || { notok "user return: restore autoLoginUser"; login_restored=; }
  fi
  if [ -n "$olddisks" ]; then
    sudo -n defaults write "$AD" AutomountDisksWithoutUserLogin -bool "$( [ "$olddisks" = 1 ] && echo true || echo false )" ||
      { notok "user return: restore automount preference"; login_restored=; }
  else
    sudo -n defaults delete "$AD" AutomountDisksWithoutUserLogin ||
      { notok "user return: remove temporary automount preference"; login_restored=; }
  fi
  [ -z "$login_restored" ] || login_changed=
}
login_cleanup_eject() {
  [ -n "$disk" ] || return 0
  if bounded 600 sudo -n diskutil eject "$disk" > /dev/null 2>&1; then disk=
  else notok "user return: cleanup eject $disk"; fi
}
if [ "$me" = vagrant ] && [ "$oldauto" = "$me" ] && [ -x "$AQUA" ] && sudo -n true 2> /dev/null; then
  cp "$W/img/ext4.img" "$W/img/login-ext4.img" || notok "before login: cannot copy ext4.img"
  login_changed=1
  sudo -n defaults write "$AD" AutomountDisksWithoutUserLogin -bool true || die "before login: enable automount"
  sudo -n defaults delete "$LW" autoLoginUser || die "before login: disable auto-login"
  sudo -n killall loginwindow || die "before login: end the console session"
  i=0; until [ "$(console)" = root ]; do i=$((i + 1)); [ $i -le 30 ] || break; sleep 1; done
  if [ "$(console)" = root ]; then ok "before login: the console is root's (the login window), after about $i s"
  else notok "before login: /dev/console is still owned by $(console) after 30 s (loginwindow restarted; the checks below may not be before-login)"; fi
  bounded 600 sudo -n screencapture -x "$OUT/before-login.png" > /dev/null 2>&1 && echo "# before-login.png taken as root" || echo "# NOTE: screencapture as root over ssh failed; no before-login.png"
  bad0=$bad; loglog=$(wc -l < /var/log/system.log 2> /dev/null | tr -d ' ') loglp=$(log_pos)
  return_pid=
  login_attach
  # spec: tools/fs.c macfuse_serves_fd -- the mount program logs which way it mounts: root's mount needs a macFUSE whose
  #       libfuse serves /dev/fd/N (MACFUSE_FD_MOUNTPOINT_SINCE); before that the before-login mount is not this release's to check
  gate= i=0
  while [ -n "$disk" ] && [ -z "$gate" ] && [ $i -lt 30 ]; do
    gate=$(tail -n +"$((${loglog:-0} + 1))" /var/log/system.log 2> /dev/null | sed -n -e 's/.*mount_[a-z0-9]*: \(macFUSE .* serves .*\)$/\1/p' -e 's/.*mount_[a-z0-9]*: \(macFUSE .* is before .*\)$/\1/p' | tail -n 1)
    [ -n "$gate" ] || { i=$((i + 1)); sleep 1; }
  done
  echo "# before login: ${gate:-the mount program logged no macFUSE gate within 30 s}"
  case $gate in
    *"is before"*)
      # spec: tools/fs.c mount_as_root -- an older macFUSE cannot mount before login at all (_linuxfs with allow_other is always refused,
      #       VM-proven): the mount program refuses with a fixed reason, and nothing is mounted and no lklfuse runs
      j=0; until tail -n +"$((${loglog:-0} + 1))" /var/log/system.log 2> /dev/null | grep -q "refused: macFUSE is too old to mount before login; update macFUSE"; do
        j=$((j + 1)); [ $j -le 30 ] || break; sleep 1
      done
      check "before login (older macFUSE): the mount program refused, saying macFUSE is too old ($gate)" sh -c 'tail -n +"$1" /var/log/system.log | grep -q "refused: macFUSE is too old to mount before login; update macFUSE"' _ "$((${loglog:-0} + 1))"
      check "before login (older macFUSE): nothing is mounted from $disk" sh -c '! mount | grep -qE "^$1(s[0-9]+)? on "' _ "$disk"
      check "before login (older macFUSE): no lklfuse runs as root" no_root_lklfuse
      if [ -n "$disk" ]; then check "before login (older macFUSE): eject leaves no lklfuse" login_eject "$disk" && disk=; fi
      check "before login (older macFUSE): no lklfuse runs as root, after the eject" no_root_lklfuse ;;
    *)
      if [ -n "$disk" ] && da_wait 300; then
        ok "before login: $dev mounted at $mp"
        echo "# before login: $(stat -f '%Sp %Su' "$mp") is the mount's mode and owner (right after the mount); lklfuse:"
        lklfuses | sed 's/^/# /'
        mount | grep -F " on $mp (" | sed 's/^/# /'
        check "before login: the mount at $mp is root's (no 'mounted by')" mounted_by_root "$mp"
        check "before login: mount shows it as macfuse_ext4" mount_type_is "$mp" macfuse_ext4
        check "before login: it is read 64 KiB at a time (lklfuse's st_blksize 65536)" blksize_is "$mp"
        # spec: tools/fs.c mount_by_root -- root's mount asks nosuid and nodev, as DiskArbitration does for every external disk:
        #       a Linux setuid-root file or device node on the volume is inert for every user allow_other lets in
        check "before login: the mount has nosuid and nodev" sh -c 'l=$(mount | grep -F " on $1 ("); echo "$l"; case $l in *nosuid*) ;; *) exit 1 ;; esac; case $l in *nodev*) ;; *) exit 1 ;; esac' _ "$mp"
        check "before login: the lklfuse serving it runs as _linuxfs, on a /dev/fd/N mountpoint" lklfuse_fd_runs
        check "before login: no lklfuse runs as root" no_root_lklfuse
        # spec: tools/open.c fuse_chan -- the opener holds the lock from before "ready" on fd 7, which lklfuse's lock= names
        check "before login: lklfuse's lock is the descriptor the opener holds (lock=/dev/fd/7)" sh -c 'ps -axww -o command= | grep "lklfuse.*lock=/dev/fd/7" | grep -qv grep'
        check "before login: the user can write and read the volume over ssh" rw_works "$mp"
        # spec: tests/lib/parity.sh census_before_login -- item 5's census before login: mdutil -s and .fseventsd, recorded only
        census_before_login "$mp"
        # platform: macFUSE (components/macfuse/version), its DETAILS.md, "A mount made for you" -- a daemon that dies leaves the mount with nobody serving it: macFUSE
        #       answers it with an error (ENXIO, the dead file system) instead of a hang, and its owner still unmounts it
        lp=$(lklfuse_fd | awk '{ print $2 }' | head -n 1)
        if [ -n "$lp" ] && kill_lklfuse "$lp"; then
          ok "before login: lklfuse ($lp) is killed"
          if macfuse_term_fixed; then check "before login: with macFUSE 5.5.0-mavericks.4 or later, SIGTERM ends lklfuse within 5 s, no SIGKILL" test "$term_clean" = 1
          else echo "# before login: this macFUSE predates 5.5.0-mavericks.4, the floor: SIGTERM may be ignored ($([ "$term_clean" = 1 ] && echo ended || echo ignored))"; fi
          check "before login: with lklfuse dead, a read of $mp fails at once instead of hanging" bounded 100 sh -c '! ls "$1"' _ "$mp"
          check "before login: with lklfuse dead, diskutil unmount still unmounts $mp" login_unmount "$mp"
          if bounded 600 sudo -n diskutil mount "$dev" > /dev/null 2>&1 && da_wait 300; then
            ok "before login: diskutil mount mounts $dev again, at $mp"
            check "before login: what the user wrote reads back" rw_reads "$mp"
            # spec: tools/fs.c mount_by_root -- the CLI failing before lklfuse answers INIT (its lock held, so lklfuse exits at
            #       once): the mount fails, nothing is left mounted, and no root mount_macfuse survives (macFUSE's, if one does)
            # spec: tools/open.c fuse_chan -- (lklfuse's own command line names /dev/fd/7, the lock the opener holds; the file is
            #       login_lock's, the one the CLI named for $dev, which the mount just made)
            lk=$(login_lock "$W/img/login-ext4.img" "$dev"); sudo -n test -f "$lk" || lk=
            if [ -n "$lk" ] && login_unmount "$mp"; then
              sudo -n -u _linuxfs /usr/bin/python -c 'import fcntl, sys, time
f = open(sys.argv[1], "a"); fcntl.flock(f, fcntl.LOCK_EX); sys.stdout.write("held\n"); sys.stdout.flush(); time.sleep(300)' "$lk" > "$W/lockhold.out" 2>&1 &
              hold=$!
              j=0; while ! grep -q held "$W/lockhold.out" 2> /dev/null && [ $j -lt 100 ]; do j=$((j + 1)); sleep 0.1; done
              bounded 1800 sudo -n diskutil mount "$dev" > "$W/lockmount.log" 2>&1; lrc=$?
              check "before login: with lklfuse's lock held, diskutil mount $dev fails ($(head -n 1 "$W/lockmount.log"))" test "$lrc" -ne 0
              check "before login: and nothing is left mounted from $dev" sh -c '! mount | grep -qE "^$1(s[0-9]+)? on "' _ "$dev"
              # spec: tools/open.c fuse_chan -- the CLI's own lock check fails before root runs mount_macfuse at all, so none lingers: within a few seconds
              check "before login: and no root mount_macfuse survives it" root_mount_macfuse_gone 5
              sudo -n kill "$hold" 2> /dev/null; sudo -n pkill -f "fcntl.flock" 2> /dev/null; wait "$hold" 2> /dev/null
              if bounded 600 sudo -n diskutil mount "$dev" > /dev/null 2>&1 && da_wait 300; then ok "before login: with the lock free, $dev mounts again"
              else notok "before login: with the lock free, $dev mounts again"; fi
            else notok "before login: find lklfuse's lock ($(login_lock "$W/img/login-ext4.img" "$dev")) and unmount $mp for the held-lock case"; fi
          else notok "before login: diskutil mount mounts $dev again"; fi
        else notok "before login: kill lklfuse ($lp)"; fi
        check "before login: eject unmounts and leaves no lklfuse" login_eject "$disk" && disk=
        check "before login: no lklfuse runs as root, after the eject" no_root_lklfuse
        if [ -z "$disk" ]; then
          login_attach
          if [ -n "$disk" ] && da_wait 300 && [ "$(console)" = root ]; then
            return_pid=$(root_lklfuse_of "$mp")
            check "before login: $dev reattached at $mp, served by lklfuse $return_pid" login_same_mount "$dev" "$mp" "$return_pid"
          else notok "before login: reattach ext4 for the returning user"; fi
        fi
      else notok "before login: the ext4 image mounted within 30 s"; echo "$out" | sed 's/^/# /'; fi ;;
  esac
  # spec: tests/parity-test.sh smoke_before_login_not_asked -- root's mount program never asks the mount daemon: no line of
  #       the daemon's, and none of a mount program's about it, since loglp (log_pos's, so through any turnover); read once, bounded
  #       (within this section's 5 minutes)
  check "before login: the mount daemon was not asked" bounded 100 mountd_not_asked "$loglp"
  if [ "$bad" != "$bad0" ]; then
    echo "# before login, what is left, to find why:"
    sudo -n ls -la /Volumes 2>&1 | sed 's/^/# /'; for m in /Volumes/*; do sudo -n ls -lad "$m" 2>&1 | sed 's/^/# /'; done
    ps -axo user,pid,command | grep -i fuse | grep -v grep | sed 's/^/# /'
    tail -n +"$((${loglog:-0} + 1))" /var/log/system.log 2> /dev/null | grep -i 'linuxfs\|diskarbitrationd\|fuse' | sed 's/^/# /'
    for f in $(sudo -n find /private/var/db/linuxfs -type f 2> /dev/null | head -n 8); do echo "# --- $f"; sudo -n head -c 4000 "$f" 2>&1 | sed 's/^/# /'; done
  fi
  restore_login
  if check "user return: $me owns the console and Aqua is ready" return_to_desktop && login_needs_mount "$gate"; then
    if check "user return: the same lklfuse still serves exactly one mount" login_same_mount "${dev:-}" "${mp:-}" "$return_pid"; then
      check "user return: $me reads the files written before login in Aqua" bounded 100 "$AQUA" sh -c '
        [ "$(id -un)" = "$2" ] && [ "$(cat "$1/da-file")" = da ] && [ "$(cat "$1/da-dir/f")" = two ]' _ "$mp" "$me"
      check "user return: Finder copies a file onto $mp and it reads back" finder_copy "$mp"
      if check "user return: $me ejects $disk in Aqua" busy_once "$mp" "$disk" "$AQUA" diskutil eject "$disk"; then
        disk=
        check "user return: lklfuse $return_pid exits" bounded 300 pid_gone "$return_pid"
      fi
      check "user return: no lklfuse runs as root" no_root_lklfuse
    fi
  fi
  login_cleanup_eject
else notok "before login: expected the vagrant Aqua guest with autoLoginUser and sudo; the before-login checks cannot run safely"; fi
fi  # part_runs smoke
finish
