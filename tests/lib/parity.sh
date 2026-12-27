# platform: host-agnostic
#   Parity library, sourced by tests/smoke-mavericks.sh, which provides ok, notok (each saying settle's notes first: settle_flush), bounded,
#   settle (tests/lib/settle.sh), OUT and W
#   (bounded takes tenths of a second, and on a timeout prints a "hung:" line and returns 124), and the checks of a
#   DiskArbitration mount census_da_root runs (da_mount_true, no_mount_failed, da_root_mount, no_owner_pseudo, with
#   info, mounted_by_root and log_since).
#   Runs one step on an HFS+ control volume and on the filesystem under test, then records or
#   compares what each did. POSIX sh, sed and diff only.
#   parity_control KIND                   makes $W/ctl/KIND.img once, prints its path
#                                         (KIND: hfs, hfsx, fat32 or exfat)
#   parity_pair CTL_DISK CTL_MP CTL_VOL FS FS_DISK FS_MP FS_VOL
#                                         sets the current pair; the HFS+ side is current
#   parity_side hfs|fs                    picks the side parity_shot photographs
#   parity WHAT CMD...                    runs CMD on each volume, @MP@ @VOL@ @DISK@ replaced, with no
#                                         stdin and bounded by PARITY_BOUND (default 600 = 60 s; a
#                                         timeout is status 124 in the record, so check says not ok);
#                                         mode is PARITY_MODE_<ITEM> (record|check), ITEM being
#                                         WHAT up to its first dot, upper-cased, other characters
#                                         becoming _; default record, anything else is not ok
#   parity_ok WHAT CMD...                 parity, for a step that must work on HFS+: in check mode, the control's
#                                         failing (status not 0, or a census_py_* "HEX errno N" line) is not ok,
#                                         since equal failures on both sides prove nothing (other steps keep error
#                                         parity: equal failures pass)
#   parity_norm MP VOL DISK               filter: MP, VOL and diskNsM become <MP>, <VOL>, <DISK>
#   parity_shot STEP                      screenshot into $OUT/<side>-STEP.png, never compared
#   The census (record-only unless PARITY_MODE_<ITEM>=check; also reads IN and L, the smoke's). Its items, numbered so in its
#   records and in these comments: 1 Unicode names, 2 the six bundles' names, 3 the plain-attach stall, 4 busy volumes,
#   5 Spotlight and fsevents, 6 Finder presentation, 7 Trash, tags and labels, case-sensitivity:
#   census_unicode FS                     item 1 (checked): names made in NFC and NFD from the shell and by Finder,
#                                         on HFS+ against FS (ext4: the smoke's da-ext4.img, the names it wrote
#                                         listed in $OUT/da-ext4.names), each opened by both forms; for ext4, IN's
#                                         ext4-names.img too, as $W/img/da-ext4-names.img ($OUT/da-ext4-names.names);
#                                         once, the FAT32 control (recorded), returned as $OUT/ctl-fat32.img.gz.
#                                         A filesystem whose steps did not run (no image, attach, time or room) is
#                                         not ok; the .names lists are written only once their image was read
#   census_stall                          item 3: the attach loops (git show 8a34bc1:tests/smoke-mavericks.sh) on HFS+ and ext4, PARITY_STALL_N times
#                                         each (unset or 0 runs nothing); counts, probe times and Fisher's p
#   census_busy FS                        item 4 (checked, but for the steps DiskArbitration's tie decides): (a)
#                                         write-then-unmount cycles and eject-after-another-volume cycles, each
#                                         side's busy count against HFS+'s; (b) a held file's unmount and ejects
#                                         (diskutil unmount force on both, checked; Force Eject on HFS+ alone
#                                         unless PARITY_BUSY_FORCE=1, recorded either way); a linuxfs disk that will not eject is recorded
#                                         (eject-failed.txt) and left, the steps going on with a fresh copy
#   census_spotlight FS                   item 5 (.fseventsd by PARITY_MODE_FSEVENTS_DA, checked; the indexing steps only when indexing is on
#                                         for the HFS+ control, census_index_mode): read-write HFS+ against FS, then
#                                         attach -readonly HFS+ against FS with ReadOnly on: mdutil -i on (HFS+ alone),
#                                         mdutil -s, an mdfind find (120 s), .Spotlight-V100 and .fseventsd,
#                                         system.log's refusals (each one's uid), who runs mds, mdworker and
#                                         fseventsd, Finder's refresh (read-write only), mdutil -i off kept across a
#                                         remount
#   census_finder FS                      item 6 (checked): screenshots (sidebar, getinfo, desktop-on, desktop-off, icon),
#                                         and item 2's FS-only getinfo-format (Finder restarted just before),
#                                         Finder's disk properties against df -k (ignore privileges and free space records), diskutil
#                                         info's fields (by mount point and by device; FS's GPT-wrapped image from IN, as
#                                         the control is partitioned), a custom .VolumeIcon.icns (not on read-only APFS)
#   census_trash_tags_case FS             item 7 (checked): Finder's delete, .Trashes/<uid> and empty trash; a tag and a
#                                         label read back, after a remount too; xattrs of 128 KiB to 128 MiB, to a
#                                         refusal, and Finder's copy of a 256 KiB one (records); pathconf(_PC_CASE_SENSITIVE)
#                                         against HFS+ and against HFSX, the one FS matches checked, and its value barred
#                                         (FS apfs, read-only: the pathconf alone)
#   census_later                          Later: Time Machine's offer and the exFAT control, against ext4
#   census_before_login MP                item 5 before login: mdutil -s and .fseventsd only
#   parity_census_part all|a|b            the census in parts, each guest of the split CI job its own: a, item 3 and items 1, 4 and 5
#                                         (within PARITY_CENSUS_MIN_A); b, items 6 and 7 and Later (PARITY_CENSUS_MIN_B); all, a then b
#                                         as one census (PARITY_CENSUS_MIN); each part makes the controls it uses and ends with the bars below
#   parity_census_all                     the controls, then all of it (PARITY_STALL_N 50), within PARITY_CENSUS_MIN;
#                                         after each step, the disks it left are freed (census_sweep, census-sweep.txt)
#                                         and Finder's dialogs dismissed (census_finder_dialogs, dialogs.txt); every
#                                         linuxfs mount's names mode (names-mode.txt) barred by census_names_bar; and
#                                         census_refusals_bar (PARITY_MODE_FSEVENTS_DA): no fseventsd, mds or mdworker refused on any of those;
#                                         each pair's linuxfs volume root's mount, true to DiskArbitration (census_pair_up's census_da_root)
#   prefixes (the items whose PARITY_MODE_ is set below): unicode, busy, spotlight, finder, trash, tags, case,
#   $AQUA (guest-macosx-aqua by its path), and every screenshot follows census_dismiss (a dialog's or an offer's, from
#   before the dialog or the attach). WHAT
#   prefixes (the items whose PARITY_MODE_ a later task sets): unicode, busy, spotlight, finder, trash, tags, case,
#   later. unicode, busy, spotlight, finder, trash, tags and case are checked (later is a record); unicode-ctl (Apple's own FAT32 against HFS+) and unicode-pair (both forms of one name,
#   which HFS+ cannot hold) stay records. What cannot be equal on two volumes (pids, times, sizes, volume names) is a plain record,
#   $OUT/parity/<what>.txt, never a parity step.

# spec: tests/parity-test.sh census_unicode_checked -- item 1 is proven: its parity steps say ok or not ok
PARITY_MODE_UNICODE=${PARITY_MODE_UNICODE:-check}
# spec: tests/parity-test.sh census_busy_modes -- item 4 is checked: (a)'s unmount cycles and (b)'s
#   held-file eject. The steps whose linuxfs outcome DiskArbitration's tie to the disk decides take PARITY_MODE_BUSY_DA:
#   while a linuxfs mount was named linuxfs@rdiskN, the next mount or unmount of any volume untied it from its disk (seen
#   on CI), after which its eject unmounted nothing and failed busy; and diskutil unmount reached it only by
#   mount point (the /Volumes/<name>?owner= entry DiskArbitration makes for a mount no disk matches), so worded it so.
#   Those are (a)'s eject cycles, and (b)'s unmounts (diskutil unmount and unmount force: their words), TextEdit's eject
#   (after the HFS+ side's unheld eject) and Finder's.
# spec: cli/linuxfs cmd_mount -- DiskArbitration's mounts are named fsname=/dev/<bsd>, as HFS+'s are (the tie holds, diskutil words them as
#   HFS+'s), and lklfuse lets go of the disk before macFUSE's unmount returns (patch 0015: the residual 0x10), so these are checked: (a)'s
#   ejects busy 0 of 3, as HFS+.
PARITY_MODE_BUSY=${PARITY_MODE_BUSY:-check}
PARITY_MODE_BUSY_DA=${PARITY_MODE_BUSY_DA:-check}
# spec: tests/parity-test.sh census_spotlight_mode -- item 5 is checked where the CI guest can show it: .fseventsd made on a linuxfs volume as on
#   HFS+ (each census_spotlight pass), no fseventsd, mds or mdworker refused on any linuxfs census mount (census_refusals_bar), and item 4's (a)
#   run with fsevents on (census_busy_fsevents). The indexing steps (mdutil -s, the mdfind find, .Spotlight-V100, mdutil -i off across a remount,
#   the read-only pass, Finder's item count) are checked only in a pass where indexing is on for the HFS+ control (census_index_mode); else
#   recorded, said why: mdutil -i on gave -400 there on CI.
PARITY_MODE_SPOTLIGHT=${PARITY_MODE_SPOTLIGHT:-check}
# spec: tests/parity-test.sh census_spotlight_da_mode -- with indexing on, the indexing steps that reach a linuxfs volume by its mount point
#   through mds (mdutil -s, mdutil -i off and the remount's mdutil -s) failed on the volume's f_mntfromname ("could not resolve path"), not on
#   item 5: they take PARITY_MODE_SPOTLIGHT_DA, checked since the mounts are named fsname=/dev/<bsd>, which mds resolves as it does HFS+'s.
PARITY_MODE_SPOTLIGHT_DA=${PARITY_MODE_SPOTLIGHT_DA:-check}
# spec: tests/parity-test.sh modes_f -- when allow_root was off every logged-in DiskArbitration mount (the mount program's process has
#   diskarbitrationd's groups, so macFUSE refused it), root's fseventsd and mds were refused there. The three steps that need them let in, all on
#   the census's DiskArbitration pairs, take PARITY_MODE_FSEVENTS_DA while PARITY_MODE_SPOTLIGHT is check: census_spotlight's .fseventsd,
#   census_refusals_bar and census_busy_fsevents; census_index_mode records the indexing steps while it is record (root's mds). Those mounts are
#   root's now (the mount daemon, on demand: allow_other is root's to give, and census_da_root checks each pair's is), so it is check, the index
#   steps with it. record stays a mode it takes.
PARITY_MODE_FSEVENTS_DA=${PARITY_MODE_FSEVENTS_DA:-check}
# spec: tests/parity-test.sh census_modes_items_6_7 -- items 6 and 7 are checked:
#   finder. (Finder's properties and diskutil info's fields, a custom .VolumeIcon.icns: census_finder), trash. (the Trash's
#   listing, .Trashes/<uid>, and Empty Trash), tags. (a tag and a label, read back and after a remount, on each filesystem) and
#   case. (pathconf against the control the filesystem matches: HFSX for the case-sensitive ones, HFS+ for case-insensitive
#   APFS). What need not or cannot be equal stays a record of its own (census_record): .Trashes itself, Finder's ignore
#   privileges (macFUSE cannot say noowners: census_finder_ignore) and free space (ext4 and xfs's 20 MiB: census_finder_free),
#   the oversized xattr and Finder's copy of one (ENOSPC, recorded), and the other control's pathconf. later. stays a record
PARITY_MODE_FINDER=${PARITY_MODE_FINDER:-check}
PARITY_MODE_TRASH=${PARITY_MODE_TRASH:-check}
PARITY_MODE_TAGS=${PARITY_MODE_TAGS:-check}
PARITY_MODE_CASE=${PARITY_MODE_CASE:-check}
# spec: tests/parity-test.sh census_record_records -- census_record WHAT CMD...: parity WHAT recorded, whatever its item's mode (PARITY_MODE_<ITEM>, as parity reads WHAT), which
#   is then as it was, set or not
census_record() {
  _crd_i=$(printf '%s' "${1%%.*}" | tr '[:lower:]' '[:upper:]' | tr -c 'A-Za-z0-9\n' _)
  eval "_crd_s=\${PARITY_MODE_$_crd_i+set} _crd_m=\${PARITY_MODE_$_crd_i-}"
  eval "PARITY_MODE_$_crd_i=record"
  parity "$@"; _crd_rc=$?
  if test -n "$_crd_s"; then eval "PARITY_MODE_$_crd_i=\$_crd_m"; else unset "PARITY_MODE_$_crd_i"; fi
  return "$_crd_rc"
}
# spec: tests/lib/parity.sh census_busy_fsevents -- census_fsevents_mode: for a step that needs root's processes let in on a DiskArbitration volume, CFM, the mode it takes
#   (PARITY_MODE_FSEVENTS_DA while PARITY_MODE_SPOTLIGHT is check, else PARITY_MODE_SPOTLIGHT's), and CFM_VAR, whose it is
census_fsevents_mode() {
  if test "${PARITY_MODE_SPOTLIGHT:-record}" = check; then CFM=$PARITY_MODE_FSEVENTS_DA CFM_VAR=PARITY_MODE_FSEVENTS_DA
  else CFM=${PARITY_MODE_SPOTLIGHT:-record} CFM_VAR=PARITY_MODE_SPOTLIGHT; fi
}

# platform: the console session's helper is not on the guest's ssh PATH, so it is called by its path (the smoke sets AQUA to the same)
AQUA=${AQUA:-/usr/local/bin/guest-macosx-aqua}

parity_control() {
  _pc_kind=$1
  case $_pc_kind in
  hfs) _pc_fs=JHFS+ _pc_name=Control ;;
  hfsx) _pc_fs=JHFSX _pc_name=Control ;;
  fat32) _pc_fs=FAT32 _pc_name=CONTROL ;;   # FAT names are upper case: diskutil refuses "Control"
  exfat) _pc_fs=ExFAT _pc_name=Control ;;
  *) echo "parity_control: unknown kind $_pc_kind" >&2; return 2 ;;
  esac
  _pc_img=$W/ctl/$_pc_kind.img
  if test ! -f "$_pc_img"; then
    mkdir -p "$W/ctl" || return 1
    bounded "${PARITY_BOUND:-600}" mkfile 128m "$_pc_img" </dev/null || { rm -f "$_pc_img"; return 1; }
    _pc_out=$(bounded "${PARITY_BOUND:-600}" hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage "$_pc_img" 2>&1 </dev/null)
    _pc_dev=$(printf '%s\n' "$_pc_out" | sed -n 's,^/dev/\(disk[0-9][0-9]*\).*,\1,p' | head -1)
    if test -z "$_pc_dev"; then
      echo "parity_control: hdiutil attach of $_pc_img failed: $_pc_out" >&2
      rm -f "$_pc_img"; return 1
    fi
    bounded "${PARITY_BOUND:-600}" diskutil eraseDisk "$_pc_fs" "$_pc_name" GPT "$_pc_dev" </dev/null >&2
    _pc_rc=$?
    bounded "${PARITY_BOUND:-600}" hdiutil detach "$_pc_dev" </dev/null >&2 || _pc_rc=1
    if test "$_pc_rc" -ne 0; then rm -f "$_pc_img"; return 1; fi
  fi
  echo "$_pc_img"
}

parity_pair() {
  PARITY_CTL_DISK=$1 PARITY_CTL_MP=$2 PARITY_CTL_VOL=$3 PARITY_FS=$4
  PARITY_FS_DISK=$5 PARITY_FS_MP=$6 PARITY_FS_VOL=$7
  PARITY_SIDE=hfs
}

parity_side() { PARITY_SIDE=$1; }

# spec: tests/lib/parity.sh parity_run -- parity_sub STRING TOKEN VALUE: STRING with every TOKEN replaced by VALUE, as text
parity_sub() {
  _ps_in=$1 _ps_out=
  while :; do
    case $_ps_in in
    *"$2"*) _ps_out=$_ps_out${_ps_in%%"$2"*}$3; _ps_in=${_ps_in#*"$2"} ;;
    *) break ;;
    esac
  done
  printf '%s' "$_ps_out$_ps_in"
}

# spec: tests/lib/parity.sh parity_norm -- parity_esc TEXT: TEXT escaped for the pattern side of a sed s command (delimiter /)
parity_esc() { printf '%s\n' "$1" | sed 's/[][\.*^$/]/\\&/g'; }

parity_norm() {
  _pn_sed=
  if test -n "$1"; then _pn_sed="s/$(parity_esc "$1")/<MP>/g"; fi
  if test -n "$2"; then _pn_sed="$_pn_sed;s/$(parity_esc "$2")/<VOL>/g"; fi
  # platform: s///g resumes after each match, so neighbouring diskN words that share a boundary need it twice (diskN or diskNsM, as a whole word)
  _pn_d='s/(^|[^A-Za-z0-9])disk[0-9]+(s[0-9]+)?([^A-Za-z0-9]|$)/\1<DISK>\3/g'
  sed "${_pn_sed#;}" | sed -E "$_pn_d;$_pn_d"
}

# spec: tests/lib/parity.sh parity -- parity_run SIDE MP VOL DISK CMD...: one run, normalized stdout, stderr and status on stdout
parity_run() {
  _pr_mp=$2 _pr_vol=$3 _pr_disk=$4; shift 4
  _pr_n=$#
  while test "$_pr_n" -gt 0; do
    _pr_a=$(parity_sub "$1" @MP@ "$_pr_mp")
    _pr_a=$(parity_sub "$_pr_a" @VOL@ "$_pr_vol")
    _pr_a=$(parity_sub "$_pr_a" @DISK@ "$_pr_disk")
    set -- "$@" "$_pr_a"; shift; _pr_n=$((_pr_n - 1))
  done
  _pr_t=$OUT/parity/.run.$$
  bounded "${PARITY_BOUND:-600}" "$@" >"$_pr_t.out" 2>"$_pr_t.err" </dev/null; _pr_st=$?
  { echo "== stdout"; awk 1 "$_pr_t.out"; echo "== stderr"; awk 1 "$_pr_t.err"; echo "== status $_pr_st"; } |
    parity_norm "$_pr_mp" "$_pr_vol"
  rm -f "$_pr_t.out" "$_pr_t.err"
}

parity() {
  _pw_what=$1; shift
  _pw_item=$(printf '%s' "${_pw_what%%.*}" | tr '[:lower:]' '[:upper:]')
  _pw_item=$(printf '%s' "$_pw_item" | tr -c 'A-Za-z0-9\n' _)
  eval "_pw_mode=\${PARITY_MODE_$_pw_item:-record}"
  case $_pw_mode in
  record|check) ;;
  *) notok "parity $_pw_what"; echo "parity: PARITY_MODE_$_pw_item is '$_pw_mode', not record or check"; return 1 ;;
  esac
  _pw_dir=$OUT/parity
  mkdir -p "$_pw_dir" || return 1
  parity_run hfs "$PARITY_CTL_MP" "$PARITY_CTL_VOL" "$PARITY_CTL_DISK" "$@" >"$_pw_dir/$_pw_what.hfs.txt"
  parity_run "$PARITY_FS" "$PARITY_FS_MP" "$PARITY_FS_VOL" "$PARITY_FS_DISK" "$@" >"$_pw_dir/$_pw_what.$PARITY_FS.txt"
  if test "$_pw_mode" = check; then
    # spec: tests/lib/parity.sh census_record -- two timeouts leave identical records, which must not pass
    if grep -q '^== status 124$' "$_pw_dir/$_pw_what.hfs.txt" "$_pw_dir/$_pw_what.$PARITY_FS.txt"; then
      _pw_hung=1
    else
      _pw_hung=0
    fi
    _pw_ctl=
    if test -n "${PARITY_EXPECT_OK:-}"; then
      _pw_st=$(sed -n 's/^== status //p' "$_pw_dir/$_pw_what.hfs.txt")
      if test "$_pw_st" != 0; then _pw_ctl="status $_pw_st"
      elif grep -q '^[0-9a-f]* errno [0-9]*$' "$_pw_dir/$_pw_what.hfs.txt"; then _pw_ctl="$(grep -c '^[0-9a-f]* errno [0-9]*$' "$_pw_dir/$_pw_what.hfs.txt") names failed"; fi
    fi
    if _pw_d=$(diff -u "$_pw_dir/$_pw_what.hfs.txt" "$_pw_dir/$_pw_what.$PARITY_FS.txt") && test "$_pw_hung" -eq 0 && test -z "$_pw_ctl"; then
      ok "parity $_pw_what"
    else
      notok "parity $_pw_what"
      test "$_pw_hung" -eq 0 || echo "parity: $_pw_what timed out (status 124)"
      test -z "$_pw_ctl" || echo "parity: $_pw_what failed on the HFS+ control ($_pw_ctl), so it proves nothing"
      printf '%s\n' "$_pw_d"
    fi
  else
    echo "# recorded $_pw_what"
  fi
}

parity_ok() { PARITY_EXPECT_OK=1; parity "$@"; _po_rc=$?; PARITY_EXPECT_OK=; return "$_po_rc"; }

parity_shot() {
  if test "$PARITY_SIDE" = hfs; then _psh_side=hfs; else _psh_side=$PARITY_FS; fi
  "$AQUA" screencapture -x "$OUT/$_psh_side-$1.png"
}

# spec: tests/lib/parity.sh parity_census_all -- the census (items 1, 3 and 4): record-only unless PARITY_MODE_<ITEM>=check
#   Each function attaches copies of its images under $W/census (the HFS+ control from parity_control, the filesystem's
#   from $W/img/FS.img), records into $OUT/parity, prints a "# recorded" line per step, and ejects what it attached.
#   Every wait goes through bounded. Variables are kept apart by a prefix per function (bash 3.2 as sh has no local).
PARITY_LIB=${PARITY_LIB:-$(cd "$(dirname "$0")" && pwd)/lib}
PARITY_PYTHON=${PARITY_PYTHON:-/usr/bin/python}
PARITY_FSTAB=${PARITY_FSTAB:-/etc/fstab}
PARITY_DALOG=${PARITY_DALOG:-/var/log/diskarbitrationd.log}
PARITY_POLLS=${PARITY_POLLS:-60}   # census_wait_*: once a second; the tests poll fewer times

# spec: tests/lib/parity.sh census_detach -- census_pause SECONDS: a sleep, bounded like every other wait
census_pause() { bounded $(($1 * 10 + 20)) sleep "$1"; }

# spec: tests/lib/parity.sh census_unicode -- census_sysctl TAG: macFUSE's tunables, once per census function (item 5 reads them)
census_sysctl() {
  mkdir -p "$OUT/parity" || return 1
  { echo "== sysctl vfs.generic.macfuse"; bounded 100 sysctl vfs.generic.macfuse 2>&1 </dev/null; echo "== status $?"; } >"$OUT/parity/$1.sysctl.txt"
}

# spec: tests/lib/parity.sh census_wait_mounted -- census_info NODE KEY: one field of diskutil info
census_info() { bounded 300 diskutil info "$1" 2>/dev/null </dev/null | sed -n "s/^ *$2: *//p" | head -n 1; }

# spec: tests/lib/parity.sh census_attach -- census_wait_mounted NODE...: waits up to PARITY_POLLS (60) s for one of the nodes to be mounted; prints its node,
#   then its mount point
census_wait_mounted() {
  _cw_k=0
  while test "$_cw_k" -lt "$PARITY_POLLS"; do
    for _cw_d; do
      if test "$(census_info "$_cw_d" Mounted)" = Yes; then
        _cw_m=$(census_info "$_cw_d" "Mount Point")
        if test -n "$_cw_m"; then printf '%s\n%s\n' "$_cw_d" "$_cw_m"; return 0; fi
      fi
    done
    _cw_k=$((_cw_k + 1)); sleep 1
  done
  return 1
}

# spec: tests/lib/parity.sh census_unicode_names -- census_attach IMAGE [nomount|readonly]: attaches (readonly: hdiutil attach -readonly); sets CA_DISK (the whole disk)
#   and CA_NODES (every node), and unless nomount waits for the mount: CA_DEV, CA_MP, CA_VOL. On failure says why and
#   detaches what it attached.
census_attach() {
  CA_DISK= CA_NODES= CA_DEV= CA_MP= CA_VOL=
  case ${2:-} in nomount) _ca_o=-nomount ;; readonly) _ca_o=-readonly ;; *) _ca_o= ;; esac
  _ca_out=$(bounded 3000 hdiutil attach $_ca_o -imagekey diskimage-class=CRawDiskImage "$1" 2>&1 </dev/null); _ca_rc=$?
  CA_NODES=$(printf '%s\n' "$_ca_out" | awk '/^\/dev\/disk/ { print $1 }' | tr '\n' ' ')
  CA_DISK=${CA_NODES%% *}
  if test -z "$CA_DISK"; then echo "# census: hdiutil attach $1 failed (exit $_ca_rc): $(printf '%s' "$_ca_out" | tr '\n' ' ')"; return 1; fi
  test "${2:-}" != nomount || return 0
  # shellcheck disable=SC2086  # the nodes are words
  if ! _ca_m=$(bounded 900 census_wait_mounted $CA_NODES); then
    echo "# census: $1 attached as $CA_DISK, not mounted within 60 s"; census_detach_checked "$CA_DISK" fs; return 1
  fi
  CA_DEV=$(printf '%s\n' "$_ca_m" | sed -n 1p) CA_MP=$(printf '%s\n' "$_ca_m" | sed -n 2p)
  CA_VOL=${CA_MP##*/}
  census_names_mode "$CA_DEV" "$CA_MP"
}

# spec: patches/lkl/0012-lklfuse-darwin-unicode.patch -- lklfuse says how it finds names in its own log
#   (patches/lkl/0012: "lklfuse: names: exact" or "scanning"), which the CLI writes afresh for each mount as
#   ~/Library/Logs/linuxfs/<basename of the raw device>.log (cli/linuxfs: log=$LOGS/$(basename "$src").log, src=/dev/rdiskN),
#   the mounting user's: the console user's, who runs the smoke, for a mount of its own; _linuxfs's (its home,
#   PARITY_ROOT_HOME), read through sudo, for root's (DiskArbitration's mounts, through the mount daemon)
PARITY_LKLOGS=${PARITY_LKLOGS:-$HOME/Library/Logs/linuxfs}
PARITY_ROOT_HOME=${PARITY_ROOT_HOME:-/private/var/db/linuxfs}
PARITY_ROOT_LKLOGS=${PARITY_ROOT_LKLOGS:-$PARITY_ROOT_HOME/Library/Logs/linuxfs}
# spec: cli/linuxfs records -- root's records: the CLI's (cli/linuxfs STATE) as _linuxfs, one file per running lklfuse named by its pid: source, mount point,
#   type, mode
PARITY_ROOT_STATE=${PARITY_ROOT_STATE:-$PARITY_ROOT_HOME/Library/Caches/dev.mavergreen.linuxfs/mounts}
# spec: tests/parity-test.sh census_fs_mp_slice -- census_fs_mp NODE [slices]: from mount's lines on stdin, the mount point of a linuxfs mount of /dev/NODE (with slices, or
#   of one of its slices, /dev/NODEsN): one whose type is one of the six macfuse_<fs> exactly. DiskArbitration's linuxfs
#   mounts are named /dev/<bsd> as the Mac's are (cli/linuxfs cmd_mount), so the type tells them apart, never the name.
census_fs_mp() {
  awk -v d="/dev/${1#/dev/}" -v sl="${2:-}" '
    BEGIN { split("ext4 ntfs btrfs xfs f2fs apfs", f, " "); for (k in f) six["macfuse_" f[k]] = 1 }
    { o = index($0, " on "); if (!o) next; src = substr($0, 1, o - 1)
      if (src != d && !(sl != "" && index(src, d "s") == 1 && substr(src, length(d) + 2) ~ /^[0-9]+$/)) next
      r = substr($0, o + 4); for (i = length(r); i > 0; i--) if (substr(r, i, 2) == " (") break
      if (i == 0) next; t = substr(r, i + 2); sub(/[,)].*$/, "", t)
      if (t in six) { print substr(r, 1, i - 1); exit } }'
}
# spec: tests/parity-test.sh census_names_mode_root -- census_names_mode NODE MP: for a linuxfs mount (census_fs_mp: /dev/NODE on MP, one of the six types), its names line, read
#   at once (the next mount of NODE writes the log afresh), appended to names-mode.txt as "NODE MP: MODE ...", or "NODE MP:
#   none (...)" when the log has none; nothing for any other mount (HFS+, FAT32). The mounter's log first: for root's mount (no
#   "mounted by"), _linuxfs's, through sudo (a stale user log for the same node, phase 1's CLI's, is not its), else the
#   user's; when it has no names line, the other
census_names_mode() {
  _cnm_n=${1#/dev/}
  _cnm_m=$(bounded 100 mount 2>/dev/null </dev/null)
  test "$(printf '%s\n' "$_cnm_m" | census_fs_mp "$_cnm_n")" = "$2" || return 0
  if printf '%s\n' "$_cnm_m" | grep -F "/dev/$_cnm_n on $2 (" | grep -q 'mounted by'; then
    _cnm_l=$(census_names_user "$_cnm_n"); test -n "$_cnm_l" || _cnm_l=$(census_names_root "$_cnm_n")
  else
    _cnm_l=$(census_names_root "$_cnm_n"); test -n "$_cnm_l" || _cnm_l=$(census_names_user "$_cnm_n")
  fi
  mkdir -p "$OUT/parity"
  echo "$_cnm_n $2: ${_cnm_l:-none (no names line in $PARITY_LKLOGS/r$_cnm_n.log or $PARITY_ROOT_LKLOGS/r$_cnm_n.log)}" >>"$OUT/parity/names-mode.txt"
}
# spec: tests/lib/parity.sh census_names_mode -- census_names_user NODE / census_names_root NODE: the last names line of the user's lklfuse log for NODE, or of _linuxfs's
#   (through sudo, bounded at 10 s)
census_names_user() { sed -n 's/^lklfuse: names: //p' "$PARITY_LKLOGS/r$1.log" 2>/dev/null | tail -n 1; }
census_names_root() { bounded 100 sudo -n cat "$PARITY_ROOT_LKLOGS/r$1.log" 2>/dev/null </dev/null | sed -n 's/^lklfuse: names: //p' | tail -n 1; }
# spec: tests/parity-test.sh census_names_bar_ok -- census_names_bar: names-mode.txt counted. With PARITY_NAMES_WANT (the smoke's: exact with macFUSE 5.5.0-mavericks.5 or
#   later, else scanning), ok when no mount ran the other mode and one at least ran the wanted one (none would prove
#   nothing); a mount whose log had no names line is counted, not failed. Without it, recorded; anything else not ok.
census_names_bar() {
  set -- $(awk '{ m = $0; sub(/^[^:]*: /, "", m); sub(/ .*/, "", m); if (m == "exact") e++; else if (m == "scanning") s++; else u++ } END { print e + 0, s + 0, u + 0, NR }' "$OUT/parity/names-mode.txt" 2>/dev/null)
  test $# -eq 4 || set -- 0 0 0 0
  _cnb_c="$1 exact, $2 scanning, $3 with no names line, of $4"
  case ${PARITY_NAMES_WANT:-} in
  '') echo "# recorded census names: ($_cnb_c)"; return 0 ;;
  exact) _cnb_o=scanning _cnb_w=$1 _cnb_x=$2 ;;
  scanning) _cnb_o=exact _cnb_w=$2 _cnb_x=$1 ;;
  *) notok "census names"; echo "census names: PARITY_NAMES_WANT is '$PARITY_NAMES_WANT', not exact or scanning"; return 1 ;;
  esac
  if test "$_cnb_x" -eq 0 && test "$_cnb_w" -gt 0; then ok "census names: no linuxfs census mount ran $_cnb_o ($_cnb_c)"; return 0; fi
  if test "$_cnb_x" -gt 0; then
    notok "census names: $_cnb_x ran $_cnb_o, though PARITY_NAMES_WANT is $PARITY_NAMES_WANT ($_cnb_c)"
    echo "census names: ran $_cnb_o: $(awk -v o="$_cnb_o" '{ m = $0; sub(/^[^:]*: /, "", m); sub(/ .*/, "", m) } m == o { x = $0; sub(/: .*/, "", x); if (k++ < 10) l = l (l == "" ? "" : ", ") x } END { print l }' "$OUT/parity/names-mode.txt")"
  else notok "census names: none ran $PARITY_NAMES_WANT, so this proves nothing ($_cnb_c)"; fi
  return 1
}

# spec: tests/lib/parity.sh census_detach -- census_holders DISK [MP]: what may hold DISK, as "# " lines: sudo lsof on MP (when given; empty once it is unmounted),
#   and on DISK's whole and raw device; every lklfuse process; DiskArbitration's view of DISK and its first slice (Mounted);
#   and mount's lines for DISK (as /dev/diskN, or an older lklfuse's linuxfs@rdiskN) or on MP. A linuxfs volume still in
#   mount's lines where DiskArbitration says not mounted is its mount untied from the disk (item 4, census_busy_ejects)
census_holders() {
  _cho_d=/dev/${1#/dev/} _cho_r=/dev/r${1#/dev/}
  if test -n "${2:-}"; then echo "# census: sudo lsof $2:"; bounded 300 sudo -n lsof "$2" 2>&1 </dev/null | head -n 40 | sed 's/^/#   /'; fi
  echo "# census: sudo lsof $_cho_d $_cho_r:"; bounded 300 sudo -n lsof "$_cho_d" "$_cho_r" 2>&1 </dev/null | head -n 40 | sed 's/^/#   /'
  echo "# census: lklfuse processes (user, pid, ppid, started, command):"
  bounded 100 ps -axww -o user=,pid=,ppid=,lstart=,command= 2>&1 </dev/null | awk '/lklfuse/ && !/awk/' | head -n 40 | sed 's/^/#   /'
  for _cho_n in "${1#/dev/}" "${1#/dev/}s1"; do echo "# census: DiskArbitration: $_cho_n Mounted: $(census_info "$_cho_n" Mounted)"; done
  echo "# census: mount, for ${1#/dev/}${2:+ or on $2}:"
  bounded 100 mount 2>&1 </dev/null | awk -v d="${1#/dev/}" -v m="${2:+ on $2 (}" '$0 ~ ("(^|[^0-9a-z])r?" d "([^0-9]|$)") || (m != "" && index($0, m)) { print "#   " $0 }'
  return 0
}

# spec: tests/parity-test.sh census_detach_checked_held_not_forced -- census_detach DISK [apple|nomount|fs] [MP]: eject. When that fails, only a disk of Apple's filesystems (HFS+, FAT32) or one
#   attached -nomount and never mounted is detached by force; a linuxfs disk (fs, the default) is not, unless
#   PARITY_BUSY_FORCE=1 (a forced unmount of a busy macFUSE volume runs on QEMU first): its failure is said, with
#   census_holders, and the eject tried once more; a second failure is said with census_holders again. What is said
#   is also appended to $OUT/parity/eject-failed.txt. Returns 1 when the disk is left attached.
census_detach() {
  test -n "$1" || return 0
  _cd_o=$(bounded 600 diskutil eject "$1" 2>&1 </dev/null) && return 0
  case ${2:-fs}:${PARITY_BUSY_FORCE:-0} in
  apple:* | nomount:* | *:1) bounded 300 hdiutil detach -force "$1" >/dev/null 2>&1 </dev/null; return ;;
  esac
  mkdir -p "$OUT/parity"
  {
    echo "# census: $(date -u +%H:%M:%S) diskutil eject $1 failed: $(printf '%s' "$_cd_o" | tr '\n' ' ')"
    census_holders "$1" "${3:-}"
  } | tee -a "$OUT/parity/eject-failed.txt"
  census_pause 2
  echo "# RETRIED census-eject: diskutil eject $1 (a linuxfs disk is not detached by force)"
  _cd_o=$(bounded 600 diskutil eject "$1" 2>&1 </dev/null) && { echo "# census: $1 ejected on the retry" >>"$OUT/parity/eject-failed.txt"; return 0; }
  {
    echo "# census: $(date -u +%H:%M:%S) diskutil eject $1 failed again; left attached: $(printf '%s' "$_cd_o" | tr '\n' ' ')"
    census_holders "$1" "${3:-}"
  } | tee -a "$OUT/parity/eject-failed.txt"
  return 1
}

# spec: tests/parity-test.sh census_detach_checked_held_not_forced -- census_detach_checked DISK SIDE: census_detach of DISK as SIDE, with its mount point, when any node of it (the whole
#   disk, s1 to s4) is mounted. When none is: a linuxfs SIDE (fs), or a disk an lklfuse names (census_lklfuse_on), or
#   one ps cannot say of, as fs, ejected only, never by force (census_attach's "not mounted within 60 s"
#   may be a slow DiskArbitration mount, its lklfuse starting; a stall's leftover likewise); otherwise (Apple's, no
#   lklfuse on it) as nomount
census_detach_checked() {
  for _cdc_n in "$1" "${1}s1" "${1}s2" "${1}s3" "${1}s4"; do
    if test "$(census_info "$_cdc_n" Mounted)" = Yes; then census_detach "$1" "$2" "$(census_info "$_cdc_n" "Mount Point")"; return; fi
  done
  test "$2" != fs || { census_detach "$1" fs; return; }
  census_lklfuse_on "$1"
  test $? -eq 1 || { census_detach "$1" fs; return; }
  census_detach "$1" nomount
}

# spec: tests/lib/parity.sh fl_plain -- census_image_disk IMAGE: the whole disk IMAGE is attached as, if it is
census_image_disk() {
  bounded 600 hdiutil info 2>/dev/null </dev/null | awk -v p="$1" '/^image-path/ { sub(/^image-path[ \t]*:[ \t]*/, ""); cur = ($0 == p) } cur && /^\/dev\/disk[0-9]+[ \t]/ { print $1; exit }'
}

# spec: tests/lib/parity.sh census_unicode -- census_copy SOURCE NAME: a fresh copy of SOURCE as $W/census/NAME.img; prints its path
census_copy() {
  mkdir -p "$W/census" && cp "$1" "$W/census/$2.img" || { echo "# census: cannot copy $1" >&2; return 1; }
  echo "$W/census/$2.img"
}
# spec: tests/parity-test.sh census_unpack -- census_unpack GZ NAME: GZ unpacked as $W/census/NAME.img (bounded at 60 s, a census_copy's work); prints its path
census_unpack() {
  mkdir -p "$W/census" && bounded 600 sh -c 'gunzip -c "$1" > "$2"' _ "$1" "$W/census/$2.img" </dev/null ||
    { rm -f "$W/census/$2.img"; echo "# census: cannot unpack $1" >&2; return 1; }
  echo "$W/census/$2.img"
}

# spec: tests/lib/parity.sh census_shot -- census_dismiss STEP: the console's alerts dismissed: the unsigned-kext one ("not from an identified developer",
#   kextd's CFUserNotification) is UserNotificationCenter's, a launchd agent that comes back on demand; whether one
#   ran is appended to $OUT/parity/alerts.txt
census_dismiss() {
  mkdir -p "$OUT/parity"
  _cdi_p=$(bounded 100 ps -axww -o pid=,command= 2>/dev/null </dev/null | awk '/UserNotificationCenter/ && !/awk/ { print $1 }' | tr '\n' ' ')
  bounded 100 "$AQUA" killall UserNotificationCenter >/dev/null 2>&1 </dev/null; _cdi_rc=$?
  echo "$1: UserNotificationCenter ${_cdi_p:+pids $_cdi_p}${_cdi_p:-not running}; killall exit $_cdi_rc" >>"$OUT/parity/alerts.txt"
}

# spec: tests/parity-test.sh census_shot_identical_refused -- census_shot STEP SIDE [nodismiss]: parity_shot for one side, bounded, after census_dismiss unless nodismiss (the
#   caller dismissed before what the shot is to show: a Finder dialog, Time Machine's offer). HFS+'s side of a step is
#   taken once: the control is the same for every filesystem, and a later census would overwrite it.
#   A filesystem's shot byte-identical to HFS+'s is no pair (seen on CI: names and trash-delete, one screen twice): it is
#   removed, and "no verdict: identical shots" said in shots.txt. The Desktop and the Privacy pane show every volume on
#   one screen, shot for each side: those are not pairs.
census_shot() {
  test "$2" != hfs || test ! -f "$OUT/hfs-$1.png" || return 0
  test "${3:-}" = nodismiss || census_dismiss "$1"
  parity_side "$2"; bounded 300 parity_shot "$1" >/dev/null 2>&1
  test "$2" != hfs || return 0
  # spec: tests/lib/parity.sh census_volume_icon -- census_volume_icon's cp put a real .VolumeIcon.icns on the volume, which wins over the linuxfs icon, and its
  #       xattr -wx of the root's Finder Info flag is stored (patches/lkl/0013-lklfuse-darwin-macxattrs.patch), so the pair is read as a pair; read-only APFS gets no icon of
  #       its own, so its shot shows the linuxfs volume icon, by design
  if test "$1" = icon; then
    mkdir -p "$OUT/parity"
    if test "$PARITY_FS" = apfs; then
      echo "icon apfs: differs from hfs-icon.png by design: read-only, so no .VolumeIcon.icns of its own, and Finder shows the linuxfs volume icon (docs/DETAILS.md, Volume icon)" >>"$OUT/parity/shots.txt"
    else
      echo "icon $PARITY_FS: read against hfs-icon.png: both show the volume's own .VolumeIcon.icns (census_volume_icon), its Finder Info custom-icon flag stored (patch 0013)" >>"$OUT/parity/shots.txt"
    fi
  fi
  case $1 in desktop-on | desktop-off | privacy | privacy-ro) return 0 ;; esac
  if test -f "$OUT/hfs-$1.png" && cmp -s "$OUT/hfs-$1.png" "$OUT/$PARITY_FS-$1.png"; then
    rm -f "$OUT/$PARITY_FS-$1.png"; mkdir -p "$OUT/parity"
    echo "$1 $PARITY_FS: byte-identical to hfs-$1.png: no verdict: identical shots" >>"$OUT/parity/shots.txt"
  fi
  return 0
}

# spec: tests/parity-test.sh census_await_seen -- census_await STEP SIDE LINE...: before STEP's shot of SIDE, up to PARITY_AWAIT_SECS (10) s by the clock, once a second,
#   for the AppleScript LINE... (in the console session, each try bounded at 5 s) to say true; how long it took, or that
#   it gave up and what the script last said, goes to shots.txt (on CI, shots lagged their dialogs). Run it under
#   bounded: census_awaited does, at PARITY_AWAIT_SECS + 7 s (the last try's 5 and a sleep's 1 over).
PARITY_AWAIT_SECS=${PARITY_AWAIT_SECS:-10}
census_await() {
  _caw_s=$1 _caw_d=$2; shift 2
  _caw_n=$#
  while test "$_caw_n" -gt 0; do set -- "$@" -e "$1"; shift; _caw_n=$((_caw_n - 1)); done
  _caw_t0=$(date +%s)
  mkdir -p "$OUT/parity"
  while :; do
    _caw_r=$(bounded 50 "$AQUA" osascript "$@" 2>&1 </dev/null | tr '\n' ' ' | sed 's/ *$//')
    _caw_k=$(($(date +%s) - _caw_t0))
    if test "$_caw_r" = true; then echo "$_caw_s $_caw_d: seen after $_caw_k s" >>"$OUT/parity/shots.txt"; return 0; fi
    test "$_caw_k" -lt "$PARITY_AWAIT_SECS" || break
    sleep 1
  done
  echo "$_caw_s $_caw_d: not seen within $PARITY_AWAIT_SECS s (photographed anyway): $_caw_r" >>"$OUT/parity/shots.txt"; return 1
}
census_awaited() { bounded $(((PARITY_AWAIT_SECS + 7) * 10)) census_await "$@" >/dev/null 2>&1; }
# spec: tests/lib/parity.sh census_await -- what census_await waits for: Finder's front window on a folder (census_await_window PATH), a Get Info window, a dialog
#   of Finder's (System Events: it needs assistive access, and without it census_await gives up), the Spotlight pane
census_await_window() { echo "tell application \"Finder\" to return (POSIX path of (target of front Finder window as alias)) is \"$1/\""; }
census_await_info='tell application "Finder" to return (class of front window) is information window'
#   spec: tests/lib/parity.sh census_trash_delete -- census_await_dialog is any dialog of Finder's: only the trash steps wait for one now (an eject's alert is
#     invisible to System Events, census_finder_ask), and theirs name no volume to match; nor can it be the other side's:
#     on HFS+ Finder moves trash-me to its Trash with no dialog, Empty Trash is asked once, and what was up is dismissed
census_await_dialog='tell application "System Events" to return exists (first window of process "Finder" whose subrole is "AXDialog" or subrole is "AXSystemDialog")'
census_await_pane='tell application "System Preferences" to return (id of current pane) is "com.apple.preference.spotlight"'

# spec: tests/parity-test.sh census_dialogs_never_default -- a "scratch 1 was ejected" dialog of Finder's, on CI,
#   stayed up for 21 min under every shot: census_dismiss's killall reaches UserNotificationCenter's alerts only.
#   census_finder_dialogs STEP: up to five of Finder's dialogs (System Events, subrole AXDialog) dismissed by their Cancel
#   button, else their OK; never by the default button or Return, which on a busy eject's dialog is Force Eject (a forced
#   eject of a busy macFUSE volume runs on QEMU first). What each said goes to dialogs.txt. When System Events cannot
#   (no assistive access, or the script failed or hung) or a dialog has neither button, Finder is restarted, which
#   closes its dialogs (and cancels nothing a census step still needs). Bounded: 30 s, and the restart's 38 (killall 30,
#   census_pause 6 bounded at 8).
#   On 10.9 Finder's eject alerts ("The disk ... wasn't ejected", Try Again / Cancel / Force Eject..., and "...
#   was ejected") are invisible to System Events (QEMU: neither Finder's windows nor a walk of its UI elements lists
#   them, on screen though they are). So once a census step asked Finder to eject (census_finder_ask marks it in
#   $W/census/finder-eject-asked, a file: bounded runs the step in a subshell), the next dismissal restarts Finder whatever System
#   Events says, and says so, once. A restart is killall: it sends no keystroke, so Force Eject is never pressed.
census_dialogs_osa='set o to ""
tell application "System Events"
	if not (exists process "Finder") then return "none (no Finder)"
	repeat 5 times
		set ds to (every window of process "Finder" whose subrole is "AXDialog" or subrole is "AXSystemDialog")
		if ds is {} then exit repeat
		set w to item 1 of ds
		set t to ""
		try
			set AppleScript'"'"'s text item delimiters to " "
			set t to (value of every static text of w) as text
		end try
		set bs to name of every button of w
		if bs contains "Cancel" then
			click button "Cancel" of w
			set o to o & "Cancel: " & t & linefeed
		else if bs contains "OK" then
			click button "OK" of w
			set o to o & "OK: " & t & linefeed
		else
			set AppleScript'"'"'s text item delimiters to ", "
			return o & "left up (" & (bs as text) & "): " & t
		end if
		delay 0.5
	end repeat
end tell
if o is "" then return "none"
return o'
census_finder_dialogs() {
  mkdir -p "$OUT/parity"
  _cfd_o=$(bounded 300 "$AQUA" osascript -e "$census_dialogs_osa" 2>&1 </dev/null); _cfd_rc=$?
  _cfd_t=$(printf '%s\n' "$_cfd_o" | sed '/^ *$/d' | awk '{ s = s (NR > 1 ? "; " : "") $0 } END { print s }')
  _cfd_r=
  if test "$_cfd_rc" -ne 0; then
    echo "$1: System Events could not ($_cfd_t): Finder restarted" >>"$OUT/parity/dialogs.txt"; census_finder_restart; _cfd_r=1
  else
    case $_cfd_o in
    *"left up ("*) echo "$1: $_cfd_t: Finder restarted" >>"$OUT/parity/dialogs.txt"; census_finder_restart; _cfd_r=1 ;;
    *) echo "$1: $_cfd_t" >>"$OUT/parity/dialogs.txt" ;;
    esac
  fi
  if test -f "$W/census/finder-eject-asked"; then
    rm -f "$W/census/finder-eject-asked"
    test -n "$_cfd_r" || census_finder_restart
    echo "$1: restarted Finder after an eject (alerts invisible to System Events on 10.9)" >>"$OUT/parity/dialogs.txt"
  fi
  return 0
}

# spec: tests/lib/parity.sh census_busy -- census_hfs_only WHAT CMD...: one step on the HFS+ side alone, recorded as parity would (WHAT.hfs.txt)
census_hfs_only() {
  _ch_what=$1; shift
  parity_run hfs "$PARITY_CTL_MP" "$PARITY_CTL_VOL" "$PARITY_CTL_DISK" "$@" >"$OUT/parity/$_ch_what.hfs.txt"
  echo "# recorded $_ch_what (HFS+ only)"
}

# spec: tests/lib/parity.sh census_unicode -- Unicode names
# spec: tests/lib/check-names.py -- Python (2.7 in the guest, 3 in the tests) given hex names: create (each file holding its own leaf name, or the errno;
#   a failed name does not stop the next), list (the directory's names as hex bytes, sorted; Finder's .DS_Store and ._
#   files left out, which noappledouble keeps off a linuxfs volume and HFS+ may have) and open (each name: ok and its
#   content, or the errno)
census_py_create='import binascii, os, sys
d = sys.argv[1]
d = d if isinstance(d, bytes) else os.fsencode(d)
for h in sys.argv[2:]:
    n = binascii.unhexlify(h)
    p = os.path.join(d, n)
    try:
        if not os.path.isdir(os.path.dirname(p)):
            os.makedirs(os.path.dirname(p))
        f = open(p, "wb"); f.write(os.path.basename(n)); f.close()
        print(h + " created")
    except (IOError, OSError) as e:
        print(h + " errno " + str(e.errno))'
census_py_list='import binascii, os, sys
d = sys.argv[1]
d = d if isinstance(d, bytes) else os.fsencode(d)
for n in sorted(os.listdir(d)):
    if n == b".DS_Store" or n.startswith(b"._"):
        continue
    print(binascii.hexlify(n).decode())'
census_py_open='import binascii, os, sys
d = sys.argv[1]
d = d if isinstance(d, bytes) else os.fsencode(d)
for h in sys.argv[2:]:
    try:
        f = open(os.path.join(d, binascii.unhexlify(h)), "rb"); c = f.read(); f.close()
        print(h + " ok " + binascii.hexlify(c).decode())
    except (IOError, OSError) as e:
        print(h + " errno " + str(e.errno))'

# spec: tests/lib/parity.sh census_unicode -- census_unicode_steps TAG [ITEM]: on the current pair, in uni-TAG: NFC caf\xc3\xa9 and NFD nai\xcc\x88ve made from the
#   shell, listed, and each opened by both forms (create then open: the ENXIO seen on CI); then a Finder New Folder with
#   an NFC name and one renamed to another, listed. Each step is ITEM.TAG.* (default unicode, checked).
census_unicode_steps() {
  _cs_t=$1 _cs_w=${2:-unicode}
  parity_ok "$_cs_w.$_cs_t.shell-create" "$PARITY_PYTHON" -c "$census_py_create" "@MP@/uni-$_cs_t" 636166c3a9 6e6169cc887665
  parity_ok "$_cs_w.$_cs_t.shell-listdir" "$PARITY_PYTHON" -c "$census_py_list" "@MP@/uni-$_cs_t"
  parity_ok "$_cs_w.$_cs_t.shell-open-both" "$PARITY_PYTHON" -c "$census_py_open" "@MP@/uni-$_cs_t" \
    636166c3a9 63616665cc81 6e6169cc887665 6e61c3af7665
  parity_ok "$_cs_w.$_cs_t.finder-newfolder" "$AQUA" osascript \
    -e "tell application \"Finder\" to make new folder at (POSIX file \"@MP@/uni-$_cs_t\" as alias) with properties {name:\"caf\" & (character id 233) & \"-finder\"}"
  parity_ok "$_cs_w.$_cs_t.finder-rename" "$AQUA" osascript -e 'tell application "Finder"' \
    -e "set f to make new folder at (POSIX file \"@MP@/uni-$_cs_t\" as alias)" \
    -e 'set name of f to "na" & (character id 239) & "ve-finder"' -e 'end tell'
  parity_ok "$_cs_w.$_cs_t.finder-listdir" "$PARITY_PYTHON" -c "$census_py_list" "@MP@/uni-$_cs_t"
}
# spec: tests/lib/parity.sh census_unicode -- census_unicode_paths TAG: the paths census_unicode_steps wrote on FS, as hex (check-names.py's PATH), one per line: the
#   two shell names as given (NFC caf\xc3\xa9, NFD nai\xcc\x88ve), and each Finder NFC name whose step exited 0 on FS (a
#   Finder step that failed there is the smoke's not ok, not a name for the fsck job to miss)
census_unicode_paths() {
  _cup=$(printf 'uni-%s' "$1" | od -An -tx1 | tr -d ' \n')2f
  printf '%s\n' "${_cup}636166c3a9" "${_cup}6e6169cc887665"
  for _cup_s in newfolder:636166c3a92d66696e646572 rename:6e61c3af76652d66696e646572; do
    grep -q '^== status 0$' "$OUT/parity/unicode.$1.finder-${_cup_s%%:*}.$1.txt" 2>/dev/null && echo "${_cup}${_cup_s#*:}"
  done
  return 0
}
# spec: tests/lib/parity.sh census_unicode_names -- census_not_run CMD FS WHY: a census call that did not run: for census_unicode in check mode (item 1 gates) not ok, with
#   why, so a filesystem never compared cannot pass; recorded, it is said; any other census's skip was said already
census_not_run() {
  case $1:${PARITY_MODE_UNICODE:-record} in
  census_unicode:check) notok "parity unicode.$2: not run ($3)" ;;
  census_unicode:*) echo "# census: census_unicode $2 not run: $3" ;;
  esac
  return 0
}

# spec: tests/parity-test.sh census_unicode_names_open_both -- census_unicode_names HFS-DISK HFS-MP HFS-VOL: the Linux-made ext4-names.img, attached as $W/img/da-ext4-names.img (the
#   smoke returns it), against the same names made on HFS+ from the shell: the root's NFC caf\xc3\xa9 and NFD
#   nai\xcc\x88ve opened by both forms (checked); pair/ listed and opened by both forms, and shown in Finder (parity_shot
#   names), recorded: HFS+ holds one of pair/'s two names. $OUT/da-ext4-names.names gives the fsck job's check-names.py
#   what must still be on disk: caf\xc3\xa9 as NFC, and the Linux-made forms as they were (--kept).
census_unicode_names() {
  rm -f "$OUT/da-ext4-names.names"
  if test ! -f "$IN/ext4-names.img.gz"; then census_not_run census_unicode names "no $IN/ext4-names.img.gz (tests/lib/unicode-images.sh)"; return 1; fi
  gunzip -c "$IN/ext4-names.img.gz" >"$W/img/da-ext4-names.img" || { census_not_run census_unicode names "cannot unpack ext4-names.img.gz"; return 1; }
  bounded 600 "$PARITY_PYTHON" -c "$census_py_create" "$2" 636166c3a9 6e6169cc887665 706169722f636166c3a9 706169722f63616665cc81 >/dev/null 2>&1 </dev/null
  census_attach "$W/img/da-ext4-names.img" || { census_not_run census_unicode names "da-ext4-names.img not attached and mounted"; return 1; }
  parity_pair "$1" "$2" "$3" ext4 "$CA_DISK" "$CA_MP" "$CA_VOL"
  parity_ok unicode.names.open-both "$PARITY_PYTHON" -c "$census_py_open" @MP@ 636166c3a9 63616665cc81 6e6169cc887665 6e61c3af7665
  # spec: tests/parity-test.sh census_unicode_names_open_both -- only now, with the image mounted and read through linuxfs, is it worth the fsck job's check
  printf '%s\n' 636166c3a9 '--kept 6e6169cc887665' '--kept 706169722f636166c3a9' '--kept 706169722f63616665cc81' >"$OUT/da-ext4-names.names"
  parity unicode-pair.names.listdir "$PARITY_PYTHON" -c "$census_py_list" @MP@/pair
  parity unicode-pair.names.open-both "$PARITY_PYTHON" -c "$census_py_open" @MP@ 706169722f636166c3a9 706169722f63616665cc81
  for _cn_s in hfs fs; do
    if test "$_cn_s" = hfs; then _cn_m=$2 _cn_n=hfs; else _cn_m=$CA_MP _cn_n=ext4; fi
    bounded 300 "$AQUA" osascript -e "tell application \"Finder\" to open (POSIX file \"$_cn_m/pair\" as alias)" >/dev/null 2>&1 </dev/null
    census_awaited names "$_cn_n" "$(census_await_window "$_cn_m/pair")"
    census_pause 1
    census_shot names "$_cn_s"
    bounded 300 "$AQUA" osascript -e 'tell application "Finder" to close every window' >/dev/null 2>&1 </dev/null
  done
  census_detach "$CA_DISK" fs "$CA_MP"
}

# spec: tests/parity-test.sh census_unicode_own_image -- PARITY_UNICODE_EXT4: the ext4 image item 1 writes its names on, $W/img/NAME.img, listed in
#   $OUT/NAME.names: the smoke's da-ext4, which its DiskArbitration section made (all); census-a's own census-ext4, so that the smoke part's
#   da-ext4 and it are two names in the fsck job's download
PARITY_UNICODE_EXT4=${PARITY_UNICODE_EXT4:-da-ext4}
# spec: tests/parity-test.sh census_unicode_checked -- census_unicode FS: item 1 on the HFS+ control against FS (ext4: $W/img/$PARITY_UNICODE_EXT4.img itself, the
#   smoke's da-ext4 or census-a's census-ext4, which the fsck job's check-names.py reads with $OUT/$PARITY_UNICODE_EXT4.names; the others: a copy); for ext4 also the Linux-made names; and once, the
#   FAT32 control (a copy) against HFS+, recorded (unicode-ctl), that copy then gzipped into OUT as ctl-fat32.img.gz for
#   the fsck job's check-names.py, which checks Apple's msdosfs wrote NFC (0012 gives vfat and exfat NF_STORE_NFC)
census_unicode() {
  _cu_fs=$1
  census_sysctl "unicode-$_cu_fs"
  test "$_cu_fs" != ext4 || rm -f "$OUT/$PARITY_UNICODE_EXT4.names"
  if test "$_cu_fs" = ext4; then
    _cu_i=$W/img/$PARITY_UNICODE_EXT4.img
    test -f "$_cu_i" || { census_not_run census_unicode ext4 "no $_cu_i (the DiskArbitration section makes it, or a census part)"; return 1; }
  else _cu_i=$(census_copy "$W/img/$_cu_fs.img" "unicode-$_cu_fs") || { census_not_run census_unicode "$_cu_fs" "cannot copy $_cu_fs.img"; return 1; }; fi
  _cu_c=$(parity_control hfs) && _cu_h=$(census_copy "$_cu_c" "unicode-hfs-$_cu_fs") ||
    { census_not_run census_unicode "$_cu_fs" "no HFS+ control"; return 1; }
  census_attach "$_cu_h" || { census_not_run census_unicode "$_cu_fs" "the HFS+ control not attached and mounted"; return 1; }
  _cu_hd=$CA_DISK _cu_hm=$CA_MP _cu_hv=$CA_VOL
  if census_attach "$_cu_i"; then
    parity_pair "$_cu_hd" "$_cu_hm" "$_cu_hv" "$_cu_fs" "$CA_DISK" "$CA_MP" "$CA_VOL"
    census_unicode_steps "$_cu_fs"
    test "$_cu_fs" != ext4 || census_unicode_paths ext4 >"$OUT/$PARITY_UNICODE_EXT4.names"
    census_detach "$CA_DISK" fs "$CA_MP"
  else census_not_run census_unicode "$_cu_fs" "${_cu_i##*/} not attached and mounted"; fi
  test "$_cu_fs" != ext4 || census_unicode_names "$_cu_hd" "$_cu_hm" "$_cu_hv"
  if test ! -f "$W/census/ctl-fat32.done"; then
    if _cu_c=$(parity_control fat32) && _cu_f=$(census_copy "$_cu_c" ctl-fat32) && census_attach "$_cu_f"; then
      parity_pair "$_cu_hd" "$_cu_hm" "$_cu_hv" fat32 "$CA_DISK" "$CA_MP" "$CA_VOL"
      census_unicode_steps fat32 unicode-ctl
      census_detach "$CA_DISK" apple
      gzip -c "$_cu_f" >"$OUT/ctl-fat32.img.gz" && : >"$W/census/ctl-fat32.done"
    else echo "# census_unicode: no FAT32 control"; fi
  fi
  census_detach "$_cu_hd" apple
}

# spec: tests/lib/parity.sh census_stall -- the plain-attach stall (the attach loop of git show 8a34bc1:tests/smoke-mavericks.sh)
# spec: tests/lib/parity.sh census_stall -- DiskArbitration with -d logs to $PARITY_DALOG; da_debug_on restarts it so, da_debug_off restores it (diagnostics only:
#   without it the loop still counts)
DADL=/private/tmp/parity-da-debug.plist DADE=/private/tmp/parity-da-debug.log
da_debug_on() {
  PARITY_DAPL=${PARITY_DAPL:-$(ls /System/Library/LaunchDaemons/*diskarbitrationd*.plist 2>/dev/null | head -n 1)}
  test -n "$PARITY_DAPL" || { echo "# no diskarbitrationd launchd plist: no debug log"; return 1; }
  bounded 300 sudo -n rm -f "$DADL" "$DADE" </dev/null
  bounded 300 sudo -n cp "$PARITY_DAPL" "$DADL" </dev/null || return 1
  # spec: tests/lib/parity.sh census_stall -- the system plist names only Program, so ProgramArguments is built, -d added, stderr kept
  bounded 300 sudo -n /usr/libexec/PlistBuddy -c 'Add :ProgramArguments array' -c 'Add :ProgramArguments: string /usr/libexec/diskarbitrationd' \
    -c 'Add :ProgramArguments: string -d' -c "Add :StandardErrorPath string $DADE" -c "Add :StandardOutPath string $DADE" "$DADL" </dev/null 2>&1 | sed 's/^/# PlistBuddy: /'
  bounded 300 sudo -n launchctl unload "$PARITY_DAPL" </dev/null 2>&1 | sed 's/^/# unload: /'
  bounded 300 sudo -n killall diskarbitrationd >/dev/null 2>&1 </dev/null; census_pause 1
  bounded 300 sudo -n launchctl load "$DADL" </dev/null 2>&1 | sed 's/^/# load: /'
  census_pause 3
  bounded 300 diskutil list >/dev/null 2>&1 </dev/null || echo "# diskutil does not answer with the debug DiskArbitration"
}
da_debug_off() {  # TAG: restores DiskArbitration, and keeps its log as $OUT/parity/TAG.diskarbitrationd.log
  test -n "${PARITY_DAPL:-}" || return 0
  bounded 300 sudo -n launchctl unload "$DADL" >/dev/null 2>&1 </dev/null
  bounded 300 sudo -n killall diskarbitrationd >/dev/null 2>&1 </dev/null; census_pause 1
  bounded 300 sudo -n launchctl load "$PARITY_DAPL" </dev/null 2>&1 | sed 's/^/# reload: /'
  census_pause 3
  bounded 600 sudo -n cat "$PARITY_DALOG" >"$OUT/parity/$1.diskarbitrationd.log" 2>/dev/null </dev/null
}
da_mark() { bounded 100 sudo -n sh -c 'printf "=== %s ===\n" "$1" >> "$2"' _ "$1" "$PARITY_DALOG" >/dev/null 2>&1 </dev/null; }
census_dalog_size() { bounded 300 sudo -n sh -c 'wc -c < "$1"' _ "$PARITY_DALOG" 2>/dev/null </dev/null | tr -d ' '; }
census_dalog_since() { bounded 300 sudo -n tail -c +"$(($1 + 1))" "$PARITY_DALOG" 2>/dev/null </dev/null; }

# spec: tests/lib/parity.sh fl_iter -- census_probe_times: filter of a DiskArbitration debug log: for each whole disk created, each node's first probe
#   success, "NODE BUNDLE Ns" (seconds after "created disk"), or "DISK none"
census_probe_times() {
  awk '
    function secs(t, a) { split(t, a, ":"); return a[1] * 3600 + a[2] * 60 + a[3] }
    / created disk, id = \/dev\/disk[0-9]+\.$/ {
      d = $0; sub(/.*id = \/dev\//, "", d); sub(/\.$/, "", d); t0[d] = secs($1); order[++n] = d; out[d] = ""; next
    }
    / probed disk, id = \/dev\/disk[0-9]+(s[0-9]+)?, with .*, success\.$/ {
      nd = $0; sub(/.*id = \/dev\//, "", nd); sub(/,.*/, "", nd); w = nd; sub(/s[0-9]+$/, "", w)
      if (!(w in t0) || ((w, nd) in seen)) next
      seen[w, nd] = 1
      b = $0; sub(/.*, with /, "", b); sub(/, success\.$/, "", b)
      e = secs($1) - t0[w]; if (e < 0) e += 86400
      out[w] = out[w] nd " " b " " e "s\n"
    }
    END { for (i = 1; i <= n; i++) printf "%s", (out[order[i]] != "" ? out[order[i]] : order[i] " none\n") }'
}

# spec: tests/lib/parity.sh fl_iter -- fl_plain IMAGE LOG: a plain attach, then up to 60 s for the mount; sets PA_DISK PA_MP PA_VERDICT; 1 for a stall
fl_plain() {
  PA_DISK= PA_MP=; pa_t0=$(date +%s)
  bounded 6000 hdiutil attach -verbose -imagekey diskimage-class=CRawDiskImage "$1" >"$2" 2>&1 </dev/null; pa_rc=$?
  PA_DISK=$(awk '/^\/dev\/disk/ { print $1; exit }' "$2")
  if test "$pa_rc" -ne 0; then
    PA_VERDICT="stalled after $(($(date +%s) - pa_t0)) s: hdiutil exit $pa_rc: $(grep -i 'hdiutil:' "$2" | tail -n 1)"
    test -n "$PA_DISK" || PA_DISK=$(census_image_disk "$1"); return 1
  fi
  # shellcheck disable=SC2046  # the nodes are words
  if pa_m=$(bounded 900 census_wait_mounted $(awk '/^\/dev\/disk/ { print $1 }' "$2")); then
    PA_MP=$(printf '%s\n' "$pa_m" | sed -n 2p); census_names_mode "$(printf '%s\n' "$pa_m" | sed -n 1p)" "$PA_MP"
    PA_VERDICT="automounted in $(($(date +%s) - pa_t0)) s"; return 0
  fi
  PA_VERDICT="stalled after $(($(date +%s) - pa_t0)) s: attached as $PA_DISK, never mounted"; return 1
}

# spec: tests/lib/parity.sh fl_iter -- fl_detach SIDE: fl_plain's disk detached; one that never mounted (a stall) is checked, so it may go as nomount
fl_detach() {
  if test -n "$PA_MP"; then census_detach "$PA_DISK" "$1" "$PA_MP"; else census_detach_checked "$PA_DISK" "$1"; fi >>"$OUT/parity/stall-detach.txt"
}

# spec: tests/lib/parity.sh census_stall -- fl_iter VOLUME(hfs|ext4) LOOP(1|2) NUMBER IMAGE: one iteration, appended to stall.txt; 1 for a stall, 2 for a setup failure
#   loop 1: attach -nomount, the noauto entry (HFS+: written by hand; ext4: linuxfs ignore), diskutil mount, the entry
#           taken away (linuxfs unignore), eject, then the plain attach that is counted
#   loop 2: a plain attach, eject, then the plain attach that is counted
#   A detach that leaves the disk attached sets FL_LEFT (census_stall then ends the volume's loops); when it
#   is the setup's (before the counted attach), the iteration is a setup failure: "IMAGE left attached"
fl_iter() {
  it_vol=$1 it_tag=$1-loop$2-$3 it_img=$4 it_via= it_fu= it_s3= it_mp= FL_LEFT=
  if test "$1" = hfs; then it_side=apple; else it_side=fs; fi
  if test "$2" = 1; then
    census_attach "$it_img" nomount || { echo "$it_tag: setup failed: no disk from attach -nomount" >>"$OUT/parity/stall.txt"; return 2; }
    it_disk=$CA_DISK
    # shellcheck disable=SC2086  # the nodes are words
    it_dv=$(bounded 900 census_wait_uuid $CA_NODES) || it_dv=
    it_dev=$(printf '%s\n' "$it_dv" | sed -n 1p) it_fu=$(printf '%s\n' "$it_dv" | sed -n 2p)
    if test -z "$it_fu"; then census_detach_checked "$it_disk" "$it_side" || FL_LEFT=1; echo "$it_tag: setup failed: no Volume UUID" >>"$OUT/parity/stall.txt"; return 2; fi
    census_pause 6   # as the earlier loop did (git show 8a34bc1): the agent's sweep may mount it first
    if test "$(census_info "$it_dev" Mounted)" = Yes; then
      it_mp=$(census_info "$it_dev" "Mount Point"); bounded 6000 diskutil unmount "$it_dev" >/dev/null 2>&1 </dev/null
    fi
    if test "$it_vol" = hfs; then
      bounded 300 sudo -n sh -c 'printf "%s\n" "$2" >> "$1"' _ "$PARITY_FSTAB" "UUID=$it_fu none hfs rw,noauto" </dev/null
    else
      bounded 6000 "$L" ignore "$it_disk" >/dev/null 2>&1 </dev/null
    fi
    if ! grep -q "^UUID=$it_fu " "$PARITY_FSTAB" 2>/dev/null; then
      census_detach_checked "$it_disk" "$it_side" || FL_LEFT=1; echo "$it_tag: setup failed: no noauto entry for UUID $it_fu" >>"$OUT/parity/stall.txt"; return 2
    fi
    da_mark "$it_tag: diskutil mount"
    bounded 6000 diskutil mount "$it_dev" >/dev/null 2>&1 </dev/null; it_s3=$?
    if it_m=$(bounded 1300 census_wait_mounted "$it_dev"); then it_mp=$(printf '%s\n' "$it_m" | sed -n 2p); census_names_mode "$it_dev" "$it_mp"; else it_s3="$it_s3, not mounted"; fi
    test "$it_vol" = hfs || bounded 6000 "$L" unignore "$it_disk" >/dev/null 2>&1 </dev/null
    if grep -q "^UUID=$it_fu " "$PARITY_FSTAB" 2>/dev/null; then
      bounded 300 sudo -n sh -c 'grep -v "^UUID=$2 " "$1" > "$1.parity"; cat "$1.parity" > "$1"; rm -f "$1.parity"' _ "$PARITY_FSTAB" "$it_fu" </dev/null
      test "$it_vol" = hfs || it_via=" | unignore left the entry: the harness took it away"
    fi
    census_detach "$it_disk" "$it_side" "$it_mp" >>"$OUT/parity/stall-detach.txt" || FL_LEFT=1
    it_first="ignore, diskutil mount (exit $it_s3), unignore, eject"
  else
    fl_plain "$it_img" "$W/census/fl-first.log"; it_first="first attach: $PA_VERDICT"
    fl_detach "$it_side" || FL_LEFT=1
  fi
  if test -n "$FL_LEFT"; then echo "$it_tag: setup failed: ${it_img##*/} left attached" >>"$OUT/parity/stall.txt"; return 2; fi
  it_dal=$(census_dalog_size); : "${it_dal:=0}"
  da_mark "$it_tag: plain attach"
  fl_plain "$it_img" "$W/census/fl-plain.log"; it_ok=$?
  it_probe=$(census_dalog_since "$it_dal" | census_probe_times | tr '\n' ',' | sed 's/,$//; s/,/, /g')
  if test "$it_ok" -ne 0; then census_dalog_since "$it_dal" | tail -n 400 >"$OUT/parity/stall-$it_tag.dalog"; fi
  fl_detach "$it_side" || FL_LEFT=1
  echo "$it_tag: $PA_VERDICT | probe ${it_probe:-none} | ${it_fu:+uuid $it_fu | }$it_first$it_via" >>"$OUT/parity/stall.txt"
  return "$it_ok"
}

# spec: tests/lib/parity.sh fl_iter -- census_wait_uuid NODE...: waits up to PARITY_POLLS (60) s for a node with a Volume UUID; prints the last such node
#   (an EFI partition, if diskutil made one, comes before the volume's), then its UUID
census_wait_uuid() {
  _cv_k=0
  while test "$_cv_k" -lt "$PARITY_POLLS"; do
    _cv_n= _cv_v=
    for _cv_d; do
      _cv_u=$(census_info "$_cv_d" "Volume UUID")
      test -z "$_cv_u" || { _cv_n=$_cv_d _cv_v=$_cv_u; }
    done
    if test -n "$_cv_v"; then printf '%s\n%s\n' "$_cv_n" "$_cv_v"; return 0; fi
    _cv_k=$((_cv_k + 1)); sleep 1
  done
  return 1
}

# spec: tests/parity-test.sh census_stall_zero -- census_stall: item 3, PARITY_STALL_N iterations (unset or 0: nothing runs) of each loop on the HFS+ control and
#   on ext4, each iteration begun only while census_due (one out of time stops the rest, and the counts say how many
#   ran); stall.txt has a line per iteration (the verdict and each probe's time), stall-summary.txt the counts and
#   Fisher's exact p per loop (tests/lib/fisher.py: the volumes differ when p < 0.05).
#   An iteration that leaves its disk attached (FL_LEFT, and the image still attached: a linuxfs disk is
#   never detached by force) ends that volume's loops, loop 2 too: every later attach of the same image would measure
#   the leftover and count a stall. It is said ("VOL stopped: IMAGE left attached at iteration N of loop L; the rest not
#   measured"), and Fisher's p is not computed for a loop it cut short or kept from running, with that reason.
census_stall() {
  st_n=${PARITY_STALL_N:-0}
  case $st_n in '' | *[!0-9]*) st_n=0 ;; esac
  if test "$st_n" -eq 0; then echo "# census_stall: PARITY_STALL_N is 0, not run"; return 0; fi
  census_sysctl stall
  st_c=$(parity_control hfs) && st_hfs=$(census_copy "$st_c" stall-hfs) && st_ext4=$(census_copy "$W/img/ext4.img" stall-ext4) ||
    { echo "# census_stall: no images"; return 1; }
  : >"$OUT/parity/stall.txt"; : >"$OUT/parity/stall-summary.txt"; : >"$OUT/parity/stall-detach.txt"
  da_debug_on
  st_x_hfs= st_x_ext4= st_xl_hfs=3 st_xl_ext4=3
  for st_vol in hfs ext4; do
    eval "st_img=\$st_$st_vol"
    for st_loop in 1 2; do
      st_s=0 st_f=0 st_i=0 st_cut= st_stop=
      eval "st_x=\$st_x_$st_vol"
      test -z "$st_x" || st_stop=" (not run: ${st_img##*/} left attached in loop 1)"
      while test -z "$st_x" && test "$st_i" -lt "$st_n"; do
        if ! st_due=$(census_due "stall $st_vol loop $st_loop from iteration $((st_i + 1)) of $st_n"); then
          printf '%s\n' "$st_due" | tee -a "$OUT/parity/stall-summary.txt"; st_cut=1; break
        fi
        st_i=$((st_i + 1))
        fl_iter "$st_vol" "$st_loop" "$st_i" "$st_img"
        case $? in 1) st_s=$((st_s + 1)) ;; 2) st_f=$((st_f + 1)) ;; esac
        if test -n "$FL_LEFT" && test -n "$(census_image_disk "$st_img")"; then
          st_x="stopped: ${st_img##*/} left attached at iteration $st_i of loop $st_loop"
          eval "st_x_$st_vol=\$st_x st_xl_$st_vol=$st_loop"
          echo "$st_vol $st_x; the rest not measured" >>"$OUT/parity/stall-summary.txt"
          st_stop=" (stopped: ${st_img##*/} left attached)"; break
        fi
      done
      eval "st_s_${st_vol}_$st_loop=$st_s st_a_${st_vol}_$st_loop=$((st_i - st_s - st_f)) st_r_${st_vol}_$st_loop=$st_i"
      echo "$st_vol loop $st_loop: $st_s stalls, $((st_i - st_s - st_f)) automounts, $st_f setup failures of $st_i${st_cut:+ (stopped early, out of time: $st_n asked)}$st_stop" >>"$OUT/parity/stall-summary.txt"
    done
  done
  da_debug_off stall
  for st_loop in 1 2; do
    eval "st_hs=\$st_s_hfs_$st_loop st_ha=\$st_a_hfs_$st_loop st_es=\$st_s_ext4_$st_loop st_ea=\$st_a_ext4_$st_loop st_hr=\$st_r_hfs_$st_loop st_er=\$st_r_ext4_$st_loop"
    st_why=
    for st_vol in hfs ext4; do
      eval "st_x=\$st_x_$st_vol st_xl=\$st_xl_$st_vol"
      test -z "$st_x" || test "$st_xl" -gt "$st_loop" || st_why="${st_why:+$st_why; }$st_vol $st_x"
    done
    if test -n "$st_why"; then st_p="not computed ($st_why)"; st_pl="Fisher p not computed: $st_why"
    else
      st_p=$(bounded 300 "$PARITY_PYTHON" "$PARITY_LIB/fisher.py" "$st_hs" "$st_ha" "$st_es" "$st_ea" 2>&1 </dev/null)
      st_pl="Fisher p = $st_p"
    fi
    if test "$st_loop" = 1; then st_what="ignore, diskutil mount, unignore, eject, plain attach"; else st_what="attach, eject, attach"; fi
    echo "loop $st_loop ($st_what): $st_pl (stalls: hfs $st_hs of $((st_hs + st_ha)), ext4 $st_es of $((st_es + st_ea)) attaches set up)" >>"$OUT/parity/stall-summary.txt"
    echo "# recorded stall loop $st_loop: hfs $st_hs/$st_hr, ext4 $st_es/$st_er, Fisher p $(if test -n "$st_why"; then echo "not computed ($st_why)"; else echo "= $st_p"; fi)"
  done
}

# spec: tests/lib/parity.sh census_busy -- busy volumes
# spec: tests/parity-test.sh census_busy_cycles -- on CI (busy.ext4.cycles, hfs 0 of 20, ext4 2 of 20):
#       at both refusals sudo lsof on the mount point printed nothing a second later; the holder, most likely Finder reading
#       linuxfs's synthetic /.VolumeIcon.icns (patch 0017), was not recorded, and the HFS+ control had no custom icon
# spec: tests/lib/parity.sh census_fsu_preflight -- census_fsu_start FILE: sudo -n fs_usage -w -f pathname in the background, appending to FILE; the root shell that execs it
#   leaves its pid in $W/census/fs_usage.pid. It returns once that pid is there and half a second more, fs_usage's moment
#   to begin tracing, so the mount that follows is seen (1.5 s at most). census_fsu_stop ends it: every start is followed
#   by a stop
census_fsu_start() {
  rm -f "$W/census/fs_usage.pid"
  sudo -n sh -c 'echo $$ >"$1"; exec fs_usage -w -f pathname' _ "$W/census/fs_usage.pid" >>"$1" 2>&1 </dev/null &
  CFSU_ON=1
  bounded 10 census_fsu_pidfile; bounded 10 sleep 0.5
}
# spec: tests/parity-test.sh census_fsu_stop_killed -- census_fsu_stop: the running fs_usage sent INT (as a ^C: it flushes at its exit), awaited; then TERM, awaited; KILLed only
#   if still there, which is said (its unflushed output is lost). 6 s at most: its pid 1, INT 1, its exit 1, TERM 1, its
#   exit 1, KILL 1
census_fsu_stop() {
  test -n "${CFSU_ON:-}" || return 0
  CFSU_ON=
  bounded 10 census_fsu_pidfile
  _cfs_p=$(cat "$W/census/fs_usage.pid" 2>/dev/null); rm -f "$W/census/fs_usage.pid"
  case $_cfs_p in '' | *[!0-9]*) echo "-- fs_usage said no pid (sudo -n refused, or it did not start)"; return 1 ;; esac
  for _cfs_s in INT TERM; do
    bounded 10 sudo -n kill -$_cfs_s "$_cfs_p" >/dev/null 2>&1 </dev/null
    bounded 10 census_pid_gone "$_cfs_p" >/dev/null 2>&1 && return 0
  done
  bounded 10 sudo -n kill -9 "$_cfs_p" >/dev/null 2>&1 </dev/null
  echo "-- fs_usage $_cfs_p did not exit on INT or TERM: KILLed, its unflushed output lost"
}
# spec: tests/parity-test.sh census_fsu_abort_started -- census_fsu_abort: what the smoke's finish runs (a signal, a die): an fs_usage a census subshell left running (its pid
#   file is still there: the subshell ended before its stop) stopped as census_fsu_stop does, then any fs_usage left at all
#   (bounded sudo -n pkill -x fs_usage; only the census runs one on the guest). Silent; 9 s at most
census_fsu_abort() {
  if test -e "$W/census/fs_usage.pid"; then CFSU_ON=1; census_fsu_stop >/dev/null 2>&1; fi
  bounded 30 sudo -n pkill -x fs_usage >/dev/null 2>&1 </dev/null
  return 0
}
# spec: tests/parity-test.sh census_fsu_preflight_on -- census_fsu_preflight: once a smoke, whether the capture can work on this guest, into $OUT/parity/fs_usage-preflight.txt:
#   sudo -n sh, sudo -n kill (its -0 on this shell), and fs_usage's first column being HH:MM:SS.frac (census_fsu_cut's cut).
#   Its last line is "capture: on" or "capture: off (why)"; census_busy_cycles captures only when on (census_fsu_on). Off
#   skips the capture, never the cycles or their bar. 21 s at most: sh 5, kill 5, fs_usage's start 1.5, a pause 1 (bounded
#   3), its stop 6
census_fsu_preflight() {
  _cfp=$OUT/parity/fs_usage-preflight.txt
  test -s "$_cfp" && return 0
  mkdir -p "$OUT/parity" "$W/census"
  _cfp_why=
  test "$(bounded 50 sudo -n sh -c 'echo ok' 2>/dev/null </dev/null)" = ok || _cfp_why="sudo -n sh refused"
  bounded 50 sudo -n kill -0 $$ >/dev/null 2>&1 </dev/null || _cfp_why="${_cfp_why:+$_cfp_why; }sudo -n kill refused"
  if test -z "$_cfp_why"; then
    _cfp_f=$W/census/preflight.fs_usage.txt; : >"$_cfp_f"
    census_fsu_start "$_cfp_f"; ls / >/dev/null 2>&1; census_pause 1
    census_fsu_stop >>"$_cfp" 2>&1
    # spec: tests/parity-test.sh census_fsu_preflight_on -- only the first column is kept: OUT is uploaded, and fs_usage sees every path on the guest
    _cfp_c=$(awk 'NR == 1 { print $1 }' "$_cfp_f"); echo "fs_usage first column: ${_cfp_c:-(no lines)}" >>"$_cfp"
    case $_cfp_c in [0-2][0-9]:[0-5][0-9]:[0-5][0-9].[0-9]*) ;; *) _cfp_why="fs_usage's lines do not begin HH:MM:SS.frac" ;; esac
    rm -f "$_cfp_f"
  fi
  if test -z "$_cfp_why"; then echo "capture: on"; else echo "capture: off ($_cfp_why)"; fi >>"$_cfp"
}
census_fsu_on() { test "$(tail -n 1 "$OUT/parity/fs_usage-preflight.txt" 2>/dev/null)" = "capture: on"; }
census_fsu_pidfile() { while ! test -s "$W/census/fs_usage.pid"; do sleep 0.1; done; }
# spec: tests/lib/parity.sh census_fsu_stop -- census_pid_gone PID: returns once PID is gone (a zombie counts as gone); run it under bounded
census_pid_gone() { while ps -o stat= -p "$1" 2>/dev/null </dev/null | grep -qv '^ *Z'; do sleep 0.1; done; }
# spec: tests/lib/parity.sh census_busy_cycles -- census_fsu_cut FILE HH:MM:SS MP: fs_usage's lines in FILE from that time on (its first column) naming MP,
#   .VolumeIcon.icns or /.vol/ (Finder opens by FSRef, so /.vol paths count). The cut compares clock times as strings, so
#   a cycle that crosses midnight (mounted 23:59:59, opened at 00:00:01) loses the lines after midnight; the record says
#   the mark, so such a gap shows
census_fsu_cut() {
  awk -v t="$2" -v m="$3" '$1 >= t && (index($0, m) || index($0, ".VolumeIcon.icns") || index($0, "/.vol/"))' "$1" 2>/dev/null
}
# spec: tests/lib/parity.sh census_busy_cycles -- census_custom_icon MP: yes when MP's root FinderInfo has kHasCustomIcon (0x0400 in fdFlags: byte 8's 0x04), else no
census_custom_icon() {
  _cci=$(bounded 50 xattr -px com.apple.FinderInfo "$1" 2>/dev/null </dev/null | tr -s ' \t' '\n\n' | grep . | sed -n 9p)
  case $_cci in
  [0-9a-fA-F][0-9a-fA-F]) if test $((0x$_cci & 4)) -ne 0; then echo yes; else echo no; fi ;;
  *) echo no ;;
  esac
}

# spec: tests/parity-test.sh census_busy_cycles -- census_busy_cycles NAME IMAGE LOG [ICON]: 20 times, a write, the volume settled (settle: Finder and
#   IconServicesAgent done with what they opened on the fresh mount, 5 s at most), then diskutil unmount; a busy unmount records who holds
#   the volume, is tried once more, and the volume is mounted again. Who holds it: at once, before any pause, the whole of
#   sudo lsof's table matched on the mount point (no stat of it), and fs_usage's opens on the volume since that cycle's
#   mount (one fs_usage runs from before the attach, stopped at a refusal or the cycles' end, started again before the
#   next mount; only when census_fsu_preflight said the capture works); then sudo lsof on the mount point, ps, DiskArbitration's dissent. With ICON (an .icns), the volume is
#   given it as its custom icon (census_volume_icon) and mounted again before the first cycle, so each counted cycle's
#   mount has it; each side says "NAME: custom icon: yes|no" before its cycles (census_busy_bar compares them). Prints the
#   busy count and the cycles run ("0 0" when IMAGE did not attach, or was not mounted again after its icon).
census_busy_cycles() {
  bc_name=$1 bc_busy=0 bc_k=0 bc_fsu=$W/census/busy-$1.fs_usage.txt
  if test "$1" = hfs; then bc_side=apple; else bc_side=fs; fi
  bc_cap=; census_fsu_on && bc_cap=1
  : >"$bc_fsu"; bc_t=$(date +%H:%M:%S); test -z "$bc_cap" || census_fsu_start "$bc_fsu"
  census_attach "$2" || { census_fsu_stop >/dev/null; rm -f "$bc_fsu"; echo "$bc_name: not attached" >>"$3"; echo 0 0; return 1; }
  bc_disk=$CA_DISK bc_dev=$CA_DEV bc_mp=$CA_MP
  if test -n "${4:-}"; then
    census_volume_icon "$bc_mp" "$4" 2>&1 | sed "s/^/$bc_name: custom icon given: /" >>"$3"
    settle "$bc_mp" >>"$3"; bounded 600 diskutil unmount "$bc_mp" >/dev/null 2>&1 </dev/null
    bc_t=$(date +%H:%M:%S); bounded 600 diskutil mount "$bc_dev" >/dev/null 2>&1 </dev/null
    if ! bc_m=$(bounded 900 census_wait_mounted "$bc_dev"); then
      census_fsu_stop >/dev/null; rm -f "$bc_fsu"; echo "$bc_name: not mounted again after its custom icon; no cycles" >>"$3"
      census_detach "$bc_disk" "$bc_side" "$bc_mp" >>"$3"; echo 0 0; return 1
    fi
    bc_mp=$(printf '%s\n' "$bc_m" | sed -n 2p); census_names_mode "$bc_dev" "$bc_mp"
  fi
  echo "$bc_name: custom icon: $(census_custom_icon "$bc_mp")" >>"$3"
  while test "$bc_k" -lt 20; do
    bc_k=$((bc_k + 1))
    bc_dal=$(census_dalog_size); : "${bc_dal:=0}"
    bounded 600 dd if=/dev/zero of="$bc_mp/busy-$bc_k" bs=65536 count=16 >/dev/null 2>&1 </dev/null
    settle "$bc_mp" | sed "s/^/cycle $bc_k: /" >>"$3"
    if bc_out=$(bounded 600 diskutil unmount "$bc_mp" 2>&1 </dev/null); then
      echo "cycle $bc_k: unmounted: $bc_out" >>"$3"
    else
      bc_busy=$((bc_busy + 1))
      {
        echo "cycle $bc_k: BUSY: $bc_out"
        echo "-- sudo lsof -n -P +c0 (the whole table), the lines naming $bc_mp"
        bounded 100 sudo -n lsof -n -P +c0 2>&1 </dev/null | awk -v m="$bc_mp" 'NR == 1 || index($0, m)'
        if test -n "$bc_cap"; then
          census_fsu_stop
          echo "-- fs_usage -w -f pathname: opens naming $bc_mp, .VolumeIcon.icns or /.vol/ since this cycle's mount ($bc_t)"
          census_fsu_cut "$bc_fsu" "$bc_t" "$bc_mp"
        else echo "-- fs_usage: not captured ($(tail -n 1 "$OUT/parity/fs_usage-preflight.txt" 2>/dev/null))"; fi
        echo "-- sudo lsof $bc_mp"; bounded 900 sudo -n lsof "$bc_mp" 2>&1 </dev/null
        echo "-- ps (mds, mdworker, fseventsd, Finder)"
        ps -axww -o user=,pid=,command= 2>&1 | grep '[m]ds\|[m]dworker\|[f]seventsd\|[F]inder'
        echo "-- dissenter (DiskArbitration's debug log since the write)"; census_dalog_since "$bc_dal" | grep -i 'dissent'
        census_pause 2
        echo "-- once more: $(bounded 600 diskutil unmount "$bc_mp" 2>&1 </dev/null)"
      } >>"$3" 2>&1
    fi
    bc_t=$(date +%H:%M:%S); test -z "$bc_cap" || test -n "${CFSU_ON:-}" || census_fsu_start "$bc_fsu"
    bounded 600 diskutil mount "$bc_dev" >/dev/null 2>&1 </dev/null
    if ! bc_m=$(bounded 900 census_wait_mounted "$bc_dev"); then echo "cycle $bc_k: not mounted again; stopping" >>"$3"; break; fi
    bc_mp=$(printf '%s\n' "$bc_m" | sed -n 2p); census_names_mode "$bc_dev" "$bc_mp"
  done
  census_fsu_stop >>"$3" 2>&1; rm -f "$bc_fsu"
  # spec: tests/parity-test.sh census_busy_cycles -- whether fseventsd had made .fseventsd, so whether the cycles ran with fsevents on (census_busy_fsevents)
  if bounded 100 test -e "$bc_mp/.fseventsd"; then bc_fe=yes; else bc_fe=no; fi
  echo "$bc_name: fsevents: .fseventsd $bc_fe" >>"$3"
  census_detach "$bc_disk" "$bc_side" "$bc_mp" >>"$3"
  echo "$bc_name: busy $bc_busy of 20" >>"$3"
  echo "$bc_busy $bc_k"
}

# spec: tests/parity-test.sh census_busy_ejects_checked -- census_busy_ejects NAME IMAGE OTHER LOG: the spurious busy eject seen on CI, PARITY_BUSY_EJECTS (3) times: IMAGE attached and
#   mounted, then another volume (OTHER, an HFS+ copy) attached and ejected, then IMAGE's disk ejected with nothing open
#   on it (settled first: settle). While a linuxfs mount was named linuxfs@rdiskN (f_mntfromname), DiskArbitration tied it to its disk only until
#   the next mount or unmount of any volume: then the disk's eject unmounted nothing, and the media eject failed busy
#   (status 0x10) under the lklfuse still serving the volume (seen on CI). Since the mounts are named fsname=/dev/<bsd>, and lklfuse
#   lets go of the disk before the unmount returns, linuxfs is to be busy no more often than HFS+, 0 of 3. A busy
#   eject records census_holders (mount still showing
#   the volume, DiskArbitration saying not mounted), then frees the volume as a user would (diskutil unmount of its mount
#   point), waits for its lklfuse to go (census_lklfuse_gone: an eject racing its exit would fail busy too) and ejects
#   it (census_detach). A cycle whose other volume did not attach proves nothing: IMAGE is ejected and the cycle not
#   counted. Not run when IMAGE is still attached (an earlier eject failed). Prints the busy count and the cycles
#   counted; stops at a disk left attached.
census_busy_ejects() {
  be_name=$1 be_busy=0 be_k=0 be_n=${PARITY_BUSY_EJECTS:-3}
  if test "$1" = hfs; then be_side=apple; else be_side=fs; fi
  if test -n "$(census_image_disk "$2")"; then echo "$be_name: eject cycles not run: ${2##*/} is still attached" >>"$4"; echo 0 0; return 1; fi
  be_t=0
  while test "$be_k" -lt "$be_n" && test "$be_t" -lt $((be_n * 2)); do
    be_t=$((be_t + 1))
    census_attach "$2" || { echo "$be_name eject $((be_k + 1)): not attached; stopping" >>"$4"; break; }
    be_k=$((be_k + 1)) be_disk=$CA_DISK be_mp=$CA_MP
    if census_attach "$3"; then census_detach "$CA_DISK" apple >>"$4"; else
      echo "$be_name eject $be_k: the other volume did not attach; not counted" >>"$4"; be_k=$((be_k - 1))
      census_detach "$be_disk" "$be_side" "$be_mp" >>"$4" || { echo "$be_name: ${2##*/} left attached; stopping" >>"$4"; break; }
      continue
    fi
    settle "$be_mp" | sed "s/^/$be_name eject $be_k: /" >>"$4"
    if be_out=$(bounded 600 diskutil eject "$be_disk" 2>&1 </dev/null); then
      echo "$be_name eject $be_k: ejected: $be_out" >>"$4"
    else
      be_busy=$((be_busy + 1))
      {
        echo "$be_name eject $be_k: BUSY: $be_out"
        census_holders "$be_disk" "$be_mp"
        echo "-- freed as a user would: $(bounded 600 diskutil unmount "$be_mp" 2>&1 </dev/null)"
        bounded 300 census_lklfuse_gone "$be_mp" || echo "-- an lklfuse still serves $be_mp 30 s after its unmount"
      } >>"$4" 2>&1
      census_detach "$be_disk" "$be_side" "$be_mp" >>"$4" || { echo "$be_name eject $be_k: left attached; stopping" >>"$4"; break; }
    fi
  done
  echo "$be_name: eject busy $be_busy of $be_k" >>"$4"
  echo "$be_busy $be_k"
}

# spec: tests/lib/parity.sh census_lklfuse_gone -- census_root_live: root's records (PARITY_ROOT_STATE, read through sudo) whose pid still runs an lklfuse (one ps), as
#   "PID<TAB>SOURCE<TAB>MP<TAB>TYPE<TAB>MODE" lines (a record outlives its lklfuse until the CLI next reads them); each read
#   bounded at 10 s, nothing when either fails
census_root_live() {
  _crl_r=$(bounded 100 sudo -n sh -c 'for f in "$1"/*; do test -f "$f" || continue; printf "%s\t" "${f##*/}"; head -n 1 "$f"; done' _ "$PARITY_ROOT_STATE" 2>/dev/null </dev/null) || return 0
  test -n "$_crl_r" || return 0
  _crl_p=$(bounded 100 ps -axww -o pid=,command= 2>/dev/null </dev/null) || return 0
  printf '%s\n' "$_crl_r" | CRL_PS=$_crl_p awk -F'\t' 'BEGIN { n = split(ENVIRON["CRL_PS"], l, "\n"); for (i = 1; i <= n; i++) if (l[i] ~ /lklfuse/) { split(l[i], w, " "); live[w[1]] = 1 } } $1 in live'
}
# spec: tests/parity-test.sh census_lklfuse_gone_waits -- census_lklfuse_gone MP: returns once no lklfuse serves MP: root's records first (a root mount's lklfuse serves /dev/fd/N, so
#   its pid is waited for), then any whose command's last argument is MP (the user's own); run it under bounded
census_lklfuse_gone() {
  for _clg_p in $(census_root_live | awk -F'\t' -v m="$1" '$3 == m { print $1 }'); do census_pid_gone "$_clg_p"; done
  while ps -axww -o command= 2>/dev/null </dev/null | awk -v m=" $1" '/lklfuse/ && !/awk/ && length($0) > length(m) && substr($0, length($0) - length(m) + 1) == m { f = 1 } END { exit !f }'; do
    sleep 0.2
  done
}

# spec: tests/parity-test.sh census_busy_bar_notok -- census_busy_bar WHAT MODE FS HFS-COUNTS FS-COUNTS N [HFS-ICON FS-ICON]: item 4(a)'s bar, from two "BUSY RUN" counts: FS
#   busy no more often than HFS+, each side run N times. With each side's custom icon (yes|no; empty is unknown), sides
#   that differ, or both unknown, prove nothing (Finder opens a custom icon on each mount). MODE check: ok, or not ok with why
#   (a side not run N times, or the icons differing, proves nothing); record: recorded; anything else is not ok, as parity says
census_busy_bar() {
  _cbb_i= _cbb_none=
  if test $# -ge 8; then
    test -n "$7$8" || _cbb_none=1
    _cbb_ih=${7:-unknown} _cbb_if=${8:-unknown}
    if test -n "$_cbb_none"; then _cbb_i="; custom icon: recorded on neither side"
    elif test "$_cbb_ih" != "$_cbb_if"; then _cbb_i="; custom icon: hfs $_cbb_ih, $3 $_cbb_if"; fi
  fi
  set -- "$1" "$2" "$3" ${4:-0 0} ${5:-0 0} "$6"
  for _cbb_v in "$4" "$5" "$6" "$7"; do case $_cbb_v in '' | *[!0-9]*) set -- "$1" "$2" "$3" 0 0 0 0 "$8"; break ;; esac; done
  _cbb_s="hfs $4 of $5, $3 $6 of $7$_cbb_i"
  case $2 in
  record) echo "# recorded $1: $_cbb_s" ;;
  check)
    if test -z "$_cbb_i" && test "$5" -eq "$8" && test "$7" -eq "$8" && test "$6" -le "$4"; then ok "parity $1 ($_cbb_s)"; else
      notok "parity $1 ($_cbb_s)"
      if test -n "$_cbb_none"; then echo "parity: $1: neither side recorded its custom icon, so it proves nothing"
      elif test -n "$_cbb_i"; then echo "parity: $1: the sides differ in custom icon (hfs $_cbb_ih, $3 $_cbb_if), so it proves nothing"; fi
      if test "$5" -ne "$8" || test "$7" -ne "$8"; then echo "parity: $1 did not run $8 times on each side, so it proves nothing"
      elif test "$6" -gt "$4"; then echo "parity: $3 was busy more often than HFS+"; fi
    fi ;;
  *) notok "parity $1"; echo "parity: its mode is '$2', not record or check" ;;
  esac
}

# spec: tests/parity-test.sh census_busy_fsevents_said -- item 4's (a) re-measured with fsevents on.
# spec: tests/parity-test.sh census_busy_fsevents_said -- census_busy_fsevents WHAT FS LOG: from census_busy_cycles' "NAME: fsevents: .fseventsd yes|no" lines in LOG, whether
#   both sides' cycles ran with fsevents on. Its mode is census_fsevents_mode's (PARITY_MODE_FSEVENTS_DA). check: ok when both
#   said yes, else not ok and why; record: recorded; anything else not ok
census_busy_fsevents() {
  _cbf_h=$(sed -n 's/^hfs: fsevents: .fseventsd //p' "$3" 2>/dev/null | tail -n 1)
  _cbf_f=$(sed -n "s/^$2: fsevents: .fseventsd //p" "$3" 2>/dev/null | tail -n 1)
  # spec: tests/parity-test.sh census_busy_fsevents_said -- .fseventsd stays on disk across the 20 remounts, so "yes" shows fseventsd let in at least once, not on every cycle
  _cbf_s="item 4 (a) with fsevents on: .fseventsd on disk after the cycles, so fseventsd let in at least once: hfs ${_cbf_h:-unknown}, $2 ${_cbf_f:-unknown}"
  census_fsevents_mode
  case $CFM in
  record) echo "# recorded $1: $_cbf_s" ;;
  check)
    if test "$_cbf_h" = yes && test "$_cbf_f" = yes; then ok "parity $1 ($_cbf_s)"; return 0; fi
    notok "parity $1 ($_cbf_s)"
    echo "parity: $1: fseventsd did not make .fseventsd on both volumes, so (a) did not run with fsevents on"; return 1 ;;
  *) notok "parity $1"; echo "parity: $CFM_VAR is '$CFM', not record or check"; return 1 ;;
  esac
}

# spec: tests/lib/parity.sh census_busy_up -- census_kib FILE: FILE's size in KiB, rounded up (0 when it is missing)
census_kib() { _ck=$(wc -c <"$1" 2>/dev/null | tr -d ' '); echo $(((${_ck:-0} + 1023) / 1024)); }
# spec: tests/lib/parity.sh census_busy_up -- census_room KIB RECORD [FLOOR]: whether $W has room for KIB more and FLOOR (PARITY_FREE_FLOOR_KB) besides; df -k's
#   free KiB, the floor and the lklfuse count are appended to RECORD, and CR_SAID says it.
#   PARITY_FREE_FLOOR_KB, 2 GiB, guards census_busy's fresh copies, which stay attached: what the run still writes
#   after it is at most the next census's copies at once (trash: HFS+, HFSX and xfs, 576 MiB), the before-login mount
#   and the finish's gzip of $W/img and copyback (under 1 GiB); 2 GiB keeps that with room over.
#   PARITY_START_FLOOR_KB, 512 MiB, guards the census's start and each step, whose own copies are counted besides (and
#   removed by census_clean after it): the margin is for the before-login mount and the finish's gzip of $W/img, which
#   compresses to little, and the copyback.
PARITY_FREE_FLOOR_KB=${PARITY_FREE_FLOOR_KB:-2097152}
PARITY_START_FLOOR_KB=${PARITY_START_FLOOR_KB:-524288}
census_room() {
  _cro_fl=${3:-$PARITY_FREE_FLOOR_KB}
  mkdir -p "$OUT/parity"
  _cro_f=$(bounded 300 df -P -k "$W" 2>/dev/null </dev/null | awk 'NR == 2 { print $4 }')
  _cro_l=$(bounded 100 ps -axww -o command= 2>/dev/null </dev/null | awk '/lklfuse/ && !/awk/' | grep -c .)
  {
    echo "# census: df -k $W: ${_cro_f:-unknown} KiB free, floor $_cro_fl KiB and $1 KiB to copy"
    echo "# census: lklfuse processes now: $_cro_l"
  } >>"$2"
  case $_cro_f in '' | *[!0-9]*) CR_SAID="free space on $W unknown (df -k)"; return 1 ;; esac
  if test "$_cro_f" -lt $((_cro_fl + $1)); then
    CR_SAID="$_cro_f KiB free on $W, under the floor $_cro_fl KiB and $1 KiB to copy"; return 1
  fi
  CR_SAID="$_cro_f KiB free on $W"
}

# spec: tests/lib/parity.sh census_busy -- census_busy_up: both volumes of census_busy attached and mounted again, if a step unmounted or ejected one. A linuxfs
#   disk whose eject fails is left attached (census_detach records it), and the steps go on with a fresh copy of FS
#   while census_room allows; else they stop for FS.
census_busy_up() {
  if test "$(census_info "$PARITY_CTL_DEV" Mounted)" = Yes && test "$(census_info "$PARITY_FS_DEV" Mounted)" = Yes; then return 0; fi
  census_detach "$(census_image_disk "$cb_h")" apple
  if ! census_detach "$(census_image_disk "$cb_i")" fs "$PARITY_FS_MP"; then
    census_room "$(census_kib "$W/img/$cb_fs.img")" "$OUT/parity/eject-failed.txt" || { echo "# census_busy $cb_fs: $CR_SAID: no fresh copy, so the busy steps stop" | tee -a "$OUT/parity/eject-failed.txt"; return 1; }
    cb_n=$((cb_n + 1))
    cb_i=$(census_copy "$W/img/$cb_fs.img" "busy-$cb_fs-$cb_n") || return 1
    echo "# census_busy $cb_fs: its disk is left attached; the steps go on with a fresh copy, ${cb_i##*/}"
  fi
  census_attach "$cb_h" || return 1
  bu_hd=$CA_DISK bu_hdev=$CA_DEV bu_hm=$CA_MP bu_hv=$CA_VOL
  census_attach "$cb_i" || return 1
  parity_pair "$bu_hd" "$bu_hm" "$bu_hv" "$cb_fs" "$CA_DISK" "$CA_MP" "$CA_VOL"
  PARITY_CTL_DEV=$bu_hdev PARITY_FS_DEV=$CA_DEV
}

# spec: tests/lib/parity.sh census_busy -- census_busy_hold shell|textedit MP...: holds MP/held.txt open, in a background shell (exec 3<) or in TextEdit
census_busy_hold() {
  bh_how=$1; shift
  for bh_m; do
    echo held >"$bh_m/held.txt"
    if test "$bh_how" = shell; then
      sh -c 'exec 3< "$1"; exec sleep 300' _ "$bh_m/held.txt" </dev/null >/dev/null 2>&1 &
      CB_HOLDERS="$CB_HOLDERS $!"
    else
      bounded 300 "$AQUA" open -a TextEdit "$bh_m/held.txt" >/dev/null 2>&1 </dev/null
    fi
  done
  census_pause 3
}
census_busy_release() {
  for br_p in $CB_HOLDERS; do kill -9 "$br_p" 2>/dev/null; wait "$br_p" 2>/dev/null; done
  CB_HOLDERS=
  bounded 300 "$AQUA" osascript -e 'tell application "TextEdit" to if it is running then quit saving no' >/dev/null 2>&1 </dev/null
}

# spec: tests/lib/parity.sh census_finder_eject -- census_finder_ask STEP MP SCRIPT: SCRIPT by osascript in the console session, in the background; MP's side is
#   photographed (STEP) once a Finder dialog is up (census_await, up to PARITY_AWAIT_SECS), and osascript is given 20 s
#   more: one still waiting is held by a dialog, and is said and stopped. What an earlier step or the other side left
#   up is dismissed first (census_finder_dialogs: on CI, HFS+'s dialog showed in ext4's shot). Run it under bounded
#   (parity does), at 160 s: the dismissal 68, census_dismiss 20, the wait 17, the shot 30, osascript's 20, and the rest.
#   When SCRIPT ejects or unmounts, its alert is invisible to System Events on 10.9 (census_finder_dialogs),
#   so a wait for it would always run out. On CI, HFS+'s alert was not up yet 4 s in, so the side is
#   photographed twice, kept both: STEP-3s after a fixed 3 s (census_pause, bounded at 5), and STEP at 15 s from
#   osascript's start (census_pause of what is left of the 15, bounded at 2 s over it; none when the first shot took
#   it all); shots.txt says so. Bound: the dismissal 68, census_dismiss 20, the pause and first shot 35 at their worst
#   (a shot of 30 leaves no second pause; a quick one leaves at most 14), the second shot 30, osascript's 20: 173, under
#   the 180 s census_busy gives it; the eject is marked ($W/census/finder-eject-asked) for the next dismissal's Finder restart. The
#   wrong-side dialog seen on CI (HFS+'s busy-eject alert in ext4's shot) is closed by that restart, before the other side's ask.
census_finder_ask() {
  fe_o=$W/census/finder-ask.out
  mkdir -p "$W/census"
  census_finder_dialogs "$1" >/dev/null 2>&1
  census_dismiss "$1"   # before the dialog, which the shot is to show
  case $3 in *"eject "* | *unmount*) fe_e=1; : >"$W/census/finder-eject-asked" ;; *) fe_e= ;; esac
  "$AQUA" osascript -e "$3" >"$fe_o" 2>&1 </dev/null &
  fe_p=$!
  if test "$2" = "$PARITY_CTL_MP"; then fe_s=hfs fe_n=hfs; else fe_s=fs fe_n=$PARITY_FS; fi
  if test -n "$fe_e"; then
    fe_t0=$(date +%s); census_pause 3; mkdir -p "$OUT/parity"
    echo "$1 $fe_n: not awaited: Finder's eject alerts are invisible to System Events on 10.9; photographed after 3 s ($1-3s) and 15 s ($1)" >>"$OUT/parity/shots.txt"
    census_shot "$1-3s" "$fe_s" nodismiss
    fe_r=$((15 - ($(date +%s) - fe_t0)))
    test "$fe_r" -le 0 || census_pause "$fe_r"
  else census_awaited "$1" "$fe_n" "$census_await_dialog"; fi
  census_shot "$1" "$fe_s" nodismiss
  fe_k=0; while kill -0 "$fe_p" 2>/dev/null && test "$fe_k" -lt 20; do fe_k=$((fe_k + 1)); sleep 1; done
  if kill -0 "$fe_p" 2>/dev/null; then kill "$fe_p" 2>/dev/null; echo "osascript still waiting 24 s after Finder's $1 (its dialog)"; fi
  wait "$fe_p"; fe_rc=$?
  cat "$fe_o"; rm -f "$fe_o"
  return "$fe_rc"
}

# spec: tests/lib/parity.sh census_busy -- census_finder_eject MP VOL: Finder's eject by AppleScript, its dialog photographed (busy-eject)
census_finder_eject() { census_finder_ask busy-eject "$1" "tell application \"Finder\" to eject disk \"$2\""; }

# spec: tests/parity-test.sh census_busy_parity_record -- census_busy_parity record|check|da WHAT CMD...: parity WHAT under PARITY_MODE_BUSY as it is, or for this step alone as
#   record, or as PARITY_MODE_BUSY_DA (da: a step DiskArbitration's tie decides)
census_busy_parity() {
  cbp_m=$PARITY_MODE_BUSY
  case $1 in record) PARITY_MODE_BUSY=record ;; da) PARITY_MODE_BUSY=$PARITY_MODE_BUSY_DA ;; esac
  shift; parity "$@"; cbp_rc=$?
  PARITY_MODE_BUSY=$cbp_m
  return "$cbp_rc"
}

# spec: tests/parity-test.sh census_busy_modes -- census_busy FS: item 4 on the HFS+ control against FS, into busy.FS.cycles.txt. (a) census_busy_cycles on each,
#   checked by census_busy_bar (PARITY_MODE_BUSY); then census_busy_ejects on each (another HFS+ copy coming and
#   going), barred by PARITY_MODE_BUSY_DA. (b) with a file held open (a shell, then TextEdit): diskutil unmount and
#   eject, and Finder's eject (parity_shot busy-eject); the shell's eject is checked, the others take PARITY_MODE_BUSY_DA.
#   diskutil unmount force runs on both (census_force_unmount: its words, its status, and whether the volume is gone),
#   cleared on QEMU first (on a busy ext4 volume it is clean, like HFS+'s: no panic, the
#   holder's descriptor revoked, lklfuse ended, the eject after it exit 0); its words are DiskArbitration's (by its tie to the disk), so it
#   takes PARITY_MODE_BUSY_DA. Force Eject (unmountDisk force, then eject) runs on HFS+ alone unless PARITY_BUSY_FORCE=1, and
#   is recorded, never checked.
# spec: tests/lib/parity.sh census_busy -- census_force_unmount MP: diskutil unmount force MP; its words, its status and whether MP is still mounted printed
census_force_unmount() {
  _cfu_o=$(bounded 600 diskutil unmount force "$1" 2>&1 </dev/null); _cfu_rc=$?
  printf '%s\n' "$_cfu_o"
  echo "diskutil unmount force: status $_cfu_rc"
  if bounded 100 mount 2>/dev/null </dev/null | grep -qF " on $1 ("; then echo "mounted afterwards: yes"; else echo "mounted afterwards: no"; fi
}
census_busy() {
  cb_fs=$1 CB_HOLDERS= cb_n=1
  census_sysctl "busy-$cb_fs"
  cb_c=$(parity_control hfs) && cb_h=$(census_copy "$cb_c" "busy-hfs-$cb_fs") && cb_o=$(census_copy "$(parity_control hfsx)" "busy-hfsx-other-$cb_fs") &&
    cb_i=$(census_copy "$W/img/$cb_fs.img" "busy-$cb_fs") || { echo "# census_busy $cb_fs: no images"; return 1; }
  # spec: tests/parity-test.sh census_busy_icon_said -- the control carries the custom volume icon linuxfs serves (the bundle's linuxfs.icns, PARITY_VOLICON_OF)
  cb_vi=
  test -z "${PARITY_VOLICON_OF:-}" || cb_vi=$(printf -- "$PARITY_VOLICON_OF" "$cb_fs")
  if test -z "$cb_vi" || ! test -f "$cb_vi"; then echo "# census_busy $cb_fs: no ${cb_vi:-PARITY_VOLICON_OF}, so the HFS+ control gets no custom icon"; cb_vi=; fi
  census_fsu_preflight
  census_fsu_on || echo "# census_busy $cb_fs: no fs_usage capture: $(tail -n 1 "$OUT/parity/fs_usage-preflight.txt" 2>/dev/null)"
  da_debug_on
  cb_log=$OUT/parity/busy.$cb_fs.cycles.txt; : >"$cb_log"
  cb_bh=$(census_busy_cycles hfs "$cb_h" "$cb_log" "$cb_vi" | tail -n 1)
  cb_bf=$(census_busy_cycles "$cb_fs" "$cb_i" "$cb_log" | tail -n 1)
  census_busy_bar "busy.$cb_fs.cycles" "$PARITY_MODE_BUSY" "$cb_fs" "$cb_bh" "$cb_bf" 20 \
    "$(sed -n 's/^hfs: custom icon: //p' "$cb_log" | tail -n 1)" "$(sed -n "s/^$cb_fs: custom icon: //p" "$cb_log" | tail -n 1)"
  census_busy_fsevents "spotlight.$cb_fs.busy-fsevents" "$cb_fs" "$cb_log"
  cb_eh=$(census_busy_ejects hfs "$cb_h" "$cb_o" "$cb_log" | tail -n 1)
  cb_ef=$(census_busy_ejects "$cb_fs" "$cb_i" "$cb_o" "$cb_log" | tail -n 1)
  census_busy_bar "busy.$cb_fs.ejects" "$PARITY_MODE_BUSY_DA" "$cb_fs" "$cb_eh" "$cb_ef" "${PARITY_BUSY_EJECTS:-3}"
  PARITY_CTL_DEV= PARITY_FS_DEV= PARITY_FS_MP=
  for cb_case in shell:unmount shell:eject textedit:unmount textedit:eject shell:finder-eject; do
    census_busy_up || { echo "# census_busy $cb_fs: cannot attach both volumes again"; break; }
    cb_how=${cb_case%%:*} cb_step=${cb_case#*:}
    census_busy_hold "$cb_how" "$PARITY_CTL_MP" "$PARITY_FS_MP"
    case $cb_case in shell:eject) cb_m=check ;; *) cb_m=da ;; esac
    case $cb_step in
    unmount) census_busy_parity "$cb_m" "busy.$cb_fs.$cb_how-unmount" diskutil unmount @MP@ ;;
    eject) census_busy_parity "$cb_m" "busy.$cb_fs.$cb_how-eject" diskutil eject @DISK@ ;;
    finder-eject)
      census_bound 1800 census_busy_parity "$cb_m" "busy.$cb_fs.finder-eject" census_finder_eject @MP@ @VOL@   # census_finder_ask's eject worst, 173 s (see it)
      # spec: tests/parity-test.sh census_busy_unmount_assistant_stopped -- Finder's refused eject leaves UnmountAssistantAgent (the console user's, not Finder's) trying the
      #   unmount and eject again every ~3 s for about 30 s, Finder restarted or not (on CI: the control's from 00:35:47
      #   to 00:36:16, ten tries, then it gave up). ext4's, begun 23 s later, was still trying when census_busy_release
      #   let the holder go, and took ext4's disk away a second later, after census_busy_up had found it mounted, so
      #   force-unmount's hold found no volume. The same agent on both sides; only its start differs. It is stopped
      #   before the holder is let go, however long the step took.
      bounded 100 "$AQUA" killall UnmountAssistantAgent >/dev/null 2>&1 </dev/null
      bounded 300 "$AQUA" killall Finder >/dev/null 2>&1 </dev/null; census_pause 6 ;;
    esac
    census_busy_release
  done
  for cb_step in force-unmount force-eject; do
    census_busy_up || break
    if test "$cb_step" = force-unmount || test "${PARITY_BUSY_FORCE:-0}" = 1; then census_busy_hold shell "$PARITY_CTL_MP" "$PARITY_FS_MP"; else census_busy_hold shell "$PARITY_CTL_MP"; fi
    if test "$cb_step" = force-unmount; then
      census_busy_parity da "busy.$cb_fs.force-unmount" census_force_unmount @MP@
    else
      set -- sh -c 'diskutil unmountDisk force "$1" && diskutil eject "$1"' _ @DISK@
      if test "${PARITY_BUSY_FORCE:-0}" = 1; then census_busy_parity record "busy.$cb_fs.$cb_step" "$@"; else census_hfs_only "busy.$cb_fs.$cb_step" "$@"; fi
    fi
    census_busy_release
  done
  census_detach "$(census_image_disk "$cb_h")" apple
  census_detach "$(census_image_disk "$cb_i")" fs "$PARITY_FS_MP"
  da_debug_off "busy-$cb_fs"
}

# spec: tests/lib/parity.sh census_spotlight -- the census's shared steps for items 5 to 7 and Later
PARITY_SYSLOG=${PARITY_SYSLOG:-/var/log/system.log}
PARITY_SPOT_SECS=${PARITY_SPOT_SECS:-120}   # census_mdfind: once a second; the tests wait less
PARITY_ICNS=${PARITY_ICNS:-/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/AlertStopIcon.icns}
# spec: tests/parity-test.sh census_worst_default -- One guest running all of it (tests/smoke-mavericks.sh LINUXFS_SMOKE_PART all) has 180 min. Before the smoke: the VM's boot and the installs, about 5. The census begins nothing after
#   PARITY_CENSUS_MIN = 132 min from the smoke's start (PARITY_T0, which the smoke sets first), and begins a step only if
#   at its worst (census_worst_min: the console hung; spotlight 33, census_finder 31, busy 40,
#   the sweep and dismissal after each counted in) it ends by 132 + 11 = 143: spotlight begins by 110, busy by 103, census_finder
#   by 112, trash/tags/case by 115 (28), unicode by 126, a stall iteration by 80. After the census come
#   census_refusals_bar (its system.log read bounded at 60 s: 1 min) and the smoke's non-admin mount (290 s at its
#   bounds: 5 min), so PARITY_CENSUS_MIN is 132, not 135. Then before login (about 5) and the copyback and uploads
#   (about 5) remain: 5 + 143 + 1 + 5 + 5 + 5 = 164 of 180, under the 165 allowed. One more step comes after the census, in
#   the before-login section and within its 5: "the mount daemon was not asked", one read of system.log bounded at 10 s.
#   The worst case rests on the 300 s bound (bounded 3000) on each hdiutil attach, which caps everything inside it:
#   DiskArbitration's probe, the mount program, the mount daemon (at most 290 s, its deadline), and a user path after
#   a late "user" (up to 100 s, then the user path's own bounds, a dialog's wait among them). Those parts are not summed to fit
#   under 300 s, and need not be: a total past 300 s ends at the attach's bound, as any hung attach does; it does not move
#   the worst case. Typical
#   steps are shorter: spotlight about 11 (its 120 s mdfind waits, remounts, Finder's refresh, the Privacy shots); a
#   busy census about 7, or about 11 with a stuck disk at each of its six re-attaches; one trash/tags/case census about
#   3; one stall iteration under 1. One CI run's census, its Finder steps not
#   run, took 50 min (the stall 30 of them); with them, and stuck disks in both busy censuses, about 90 are expected,
#   well inside 135. With PARITY_STALL_N=50 (the smoke now sets 0) the stall's 30 min come first,
#   about 90 in all, plus item 2's Finder restart and getinfo-format shot in each census_finder (about 15 s typical, 2.5 of
#   census_finder's 24 at worst). A stall iteration's worst is 60 min (census_worst_min), and census_stall asks census_due
#   "stall ..." before each of its 200 iterations, so none begins after minute 80 (63, the sweep after
#   it counted) and every one ends by 143 like every other step (164 of 180 in all, as above). A step's larger worst
#   case (31, 33, 40) moves only when it may begin, never that end.
PARITY_CENSUS_MIN=${PARITY_CENSUS_MIN:-132}
# spec: tests/parity-test.sh census_part_min_defaults -- The split guest job (on-mavericks.yml on-mavericks, one guest a part, side by side): each census part
#   has a deadline and a timeout of its own, the same arithmetic as above with that part's steps alone, and no non-admin mount or before-login
#   section after it. Boot and installs are counted at 7 (run 46319805793 measured about 7; the 5 above was its estimate).
#   census-a (parity_census_part a): PARITY_CENSUS_MIN_A = 56, so each step ends by 56 + 11 = 67 at its worst: spotlight begins by 34, busy by 27,
#   unicode by 50, the stall (no loop at PARITY_STALL_N=0, but asked at its 63) by 4. Then the refusals bar (1) and the copyback and uploads (5):
#   7 + 67 + 1 + 5 = 80 of its 90 minutes, 10 in reserve (eleven twelfths of 90 is 82.5, the 165 of 180 above). Typical: unicode 1.5 (all five),
#   busy and spotlight 17.5 (run 46319805793), so spotlight begins about minute 15 (about 26 with a stuck disk at each busy re-attach), under 34;
#   the settles add about 2.5 (two busy censuses of about 1.2 min), so the second busy begins about minute 10, under 27.
#   census-b (parity_census_part b): PARITY_CENSUS_MIN_B = 52, each step ending by 63: census_finder begins by 32, trash/tags/case by 35, Later by
#   54: 7 + 63 + 1 + 5 = 76 of its 85, 9 in reserve (77.9 allowed). Typical: census_finder 6.5 (all six), trash/tags/case 8.5, so the last
#   trash/tags/case begins about minute 16, under 35.
PARITY_CENSUS_MIN_A=${PARITY_CENSUS_MIN_A:-56}
PARITY_CENSUS_MIN_B=${PARITY_CENSUS_MIN_B:-52}

# spec: tests/parity-test.sh census_pair_up_da_root -- census_pair_up CTL-IMAGE FS-IMAGE FS [readonly]: attaches both (the control -readonly when readonly) and makes them
#   the pair (PARITY_CTL_DEV and PARITY_FS_DEV the mounted nodes); 1 when either fails, with what did attach ejected;
#   and checks the linuxfs volume as the smoke's da_cycle does: census_da_root, since its attach
census_pair_up() {
  census_attach "$1" ${4:-} || return 1
  _cp_hd=$CA_DISK _cp_hm=$CA_MP _cp_hv=$CA_VOL _cp_hdev=$CA_DEV _cp_pos=$(census_log_pos)
  census_attach "$2" || { census_detach "$_cp_hd" apple; return 1; }
  parity_pair "$_cp_hd" "$_cp_hm" "$_cp_hv" "$3" "$CA_DISK" "$CA_MP" "$CA_VOL"
  PARITY_CTL_DEV=$_cp_hdev PARITY_FS_DEV=$CA_DEV
  census_da_root "$CA_DEV" "$CA_MP" "$3" "$_cp_pos"
  return 0
}
# spec: tests/parity-test.sh census_da_root_ok -- census_da_root DEV MP FS POS: a DiskArbitration mount of FS at MP from DEV, attached since POS (census_log_pos), is root's and
#   true to DiskArbitration: the smoke's da_mount_true, no_mount_failed, da_root_mount and no_owner_pseudo, together one check
#   bounded at 10 s, said ok, or not ok with what they printed (the first to fail last)
census_da_root() {
  if _cdr_o=$(bounded 100 census_da_root_checks "$@" 2>&1 </dev/null); then ok "census $3: $1 on $2 is root's mount, true to DiskArbitration"
  else notok "census $3: $1 on $2 is root's mount, true to DiskArbitration"; printf '%s\n' "$_cdr_o" | sed 's/^/# /'; fi
}
census_da_root_checks() { da_mount_true "$1" "$2" "$3" && no_mount_failed "$4" && da_root_mount "$2" "$1" "$3" "$4" && no_owner_pseudo "$2" "$4"; }
# spec: tests/lib/parity.sh census_remount_pair -- census_pair_down: the pair ejected (the control as Apple's, the other as linuxfs's); 1 when the latter is left attached
census_pair_down() {
  census_detach "$PARITY_FS_DISK" fs "$PARITY_FS_MP"; _cpd_rc=$?
  census_detach "$PARITY_CTL_DISK" apple
  return "$_cpd_rc"
}
# spec: tests/lib/parity.sh census_spotlight -- census_remount_pair CTL-IMAGE FS-IMAGE [readonly]: the pair ejected and attached again
census_remount_pair() {
  census_pair_down || { echo "# census: $PARITY_FS_DISK is still attached, so no remount"; return 1; }
  census_pair_up "$1" "$2" "$PARITY_FS" ${3:-}
}
# spec: tests/lib/parity.sh parity_pair -- census_both CMD...: CMD once with each volume of the pair's mount point as its last argument, each output headed
census_both() { for _cb_m in "$PARITY_CTL_MP" "$PARITY_FS_MP"; do echo "== $_cb_m"; "$@" "$_cb_m" 2>&1; done; }
# spec: tests/lib/parity.sh census_busy -- census_bound TENTHS CMD...: CMD with PARITY_BOUND set to TENTHS, PARITY_BOUND then as it was
census_bound() {
  _cbd_old=${PARITY_BOUND-unset}; PARITY_BOUND=$1; shift
  "$@"; _cbd_rc=$?
  if test "$_cbd_old" = unset; then unset PARITY_BOUND; else PARITY_BOUND=$_cbd_old; fi
  return "$_cbd_rc"
}
# spec: tests/lib/parity.sh census_refresh -- census_osa LINE...: an AppleScript in the console session, bounded, its output dropped
census_osa() {
  _co_n=$#
  while test "$_co_n" -gt 0; do set -- "$@" -e "$1"; shift; _co_n=$((_co_n - 1)); done
  bounded 300 "$AQUA" osascript "$@" >/dev/null 2>&1 </dev/null
}
census_finder_restart() { bounded 300 "$AQUA" killall Finder >/dev/null 2>&1 </dev/null; census_pause 6; }
# spec: tests/parity-test.sh smoke_syslog_shared -- system.log since a point (on CI it kept only its
#   last 3000 lines, the census's last 9 minutes): the lines after LINES of the file whose first line was FIRST. The
#   smoke's finish and the census (census_log_since) share it.
#   10.9 rotates system.log by size at any time (/etc/asl.conf: rotate=seq compress file_max=5M, by
#   aslmanager), gzipped, newest first: LOG.0.gz, LOG.1.gz, ... So when it turned over since (its first line
#   differs), the rotated files are walked back, up to LOG.19 (bounded), to the one FIRST began: its rest, the newer
#   rotated files, then LOG. A .bz2 (newsyslog's) is read where there is no .gz. When none began with FIRST, that is
#   said, and LOG.0 and LOG follow whole.
syslog_rotated() {  # LOG N: rotated file N of LOG, decompressed (nothing when there is none)
  if test -f "$1.$2.gz"; then gzip -dc "$1.$2.gz"; elif test -f "$1.$2.bz2"; then bzcat "$1.$2.bz2"; fi
}
syslog_since() {  # LINES FIRST [LOG]
  _sls_l=${3:-/var/log/system.log}
  if test "$(head -n 1 "$_sls_l" 2> /dev/null)" = "$2"; then tail -n +"$((${1:-0} + 1))" "$_sls_l"; return; fi
  _sls_n=0 _sls_f=
  while test "$_sls_n" -lt 20; do
    test -f "$_sls_l.$_sls_n.gz" || test -f "$_sls_l.$_sls_n.bz2" || break
    if test "$(syslog_rotated "$_sls_l" "$_sls_n" 2> /dev/null | head -n 1)" = "$2"; then _sls_f=$_sls_n; break; fi
    _sls_n=$((_sls_n + 1))
  done
  if test -n "$_sls_f"; then
    syslog_rotated "$_sls_l" "$_sls_f" 2> /dev/null | tail -n +"$((${1:-0} + 1))"
    while test "$_sls_f" -gt 0; do _sls_f=$((_sls_f - 1)); syslog_rotated "$_sls_l" "$_sls_f" 2> /dev/null; done
  else
    echo "# syslog_since: no rotated $_sls_l.N (of $_sls_n) began with the first line given; $_sls_l.0 and $_sls_l whole"
    syslog_rotated "$_sls_l" 0 2> /dev/null
  fi
  cat "$_sls_l"
}
census_log_lines() { wc -l <"$PARITY_SYSLOG" 2>/dev/null | tr -d ' '; }
# spec: tests/parity-test.sh census_log_pos -- census_log_pos: system.log's position now, "LINES|FIRST" (its length and its first line), for census_log_since
#   (printf, never echo, whose xpg_echo on 10.9's /bin/sh rewrites a backslash in that first line)
census_log_pos() { printf '%s|%s\n' "$(census_log_lines)" "$(head -n 1 "$PARITY_SYSLOG" 2>/dev/null)"; }
# spec: tests/parity-test.sh census_log_since_backslash -- census_log_since POS: system.log after POS (census_log_pos's), read through any turnover since by syslog_since; a bare
#   line count (no |) is read in the current file alone
census_log_since() {
  case $1 in
  *'|'*) syslog_since "${1%%|*}" "${1#*|}" "$PARITY_SYSLOG" 2>/dev/null ;;
  *) tail -n +"$((${1:-0} + 1))" "$PARITY_SYSLOG" 2>/dev/null ;;
  esac
}
census_refusal_re='Operation not permitted|Permission denied|EPERM|EACCES'

# spec: tests/lib/parity.sh census_spotlight -- Spotlight and fsevents
# spec: tests/parity-test.sh census_mdfind_not_found -- census_mdfind MP NAME SECONDS-FILE: up to PARITY_SPOT_SECS s (by the clock; each mdfind bounded at 10 s) for
#   mdfind -onlyin MP to find NAME; the seconds it took go
#   to SECONDS-FILE (they differ between volumes)
census_mdfind() {
  _cm_t0=$(date +%s)
  while :; do
    _cm_f=$(bounded 100 mdfind -onlyin "$1" -name "$2" 2>&1 </dev/null)
    _cm_k=$(($(date +%s) - _cm_t0))
    if test -n "$_cm_f"; then echo "found: $_cm_f"; echo "$1: found after $_cm_k s" >>"$3"; return 0; fi
    test "$_cm_k" -lt "$PARITY_SPOT_SECS" || break
    sleep 1
  done
  echo "not found within $PARITY_SPOT_SECS s"; echo "$1: not found within $PARITY_SPOT_SECS s" >>"$3"; return 1
}
# spec: tests/lib/parity.sh census_spotlight_steps -- census_dirs MP NAME...: whether each MP/NAME exists
census_dirs() { _cd_m=$1; shift; for _cd_n; do if test -e "$_cd_m/$_cd_n"; then echo "$_cd_n: yes"; else echo "$_cd_n: no"; fi; done; }
# spec: tests/parity-test.sh census_refusals_bar_ok -- census_refusals LINE MP: system.log's refusals after line LINE that name MP
census_refusals() { census_log_since "$1" | grep -E "$census_refusal_re" | grep -F -- "$2"; return 0; }
# spec: tests/lib/parity.sh census_spotlight_steps -- census_refusal_uids: filter: each line, then the uid and user of the process it names (name[pid]:), while it runs
census_refusal_uids() {
  while IFS= read -r _cr_l; do
    printf '%s\n' "$_cr_l"
    _cr_p=$(printf '%s\n' "$_cr_l" | sed -n 's/^[^[]*[A-Za-z0-9_.]\[\([0-9][0-9]*\)\]:.*/\1/p')
    test -n "$_cr_p" || continue
    _cr_u=$(ps -o uid=,user= -p "$_cr_p" 2>/dev/null | sed 's/^ *//; s/  */ /g')
    echo "#   pid $_cr_p: uid ${_cr_u:-unknown (it has exited)}"
  done
}
# spec: tests/lib/parity.sh census_spotlight_steps -- census_md_users: the user, uid, pid and command of every mds, mds_stores, mdworker, mdflagwriter and fseventsd
census_md_users() {
  ps -axww -o user=,uid=,pid=,command= 2>/dev/null |
    awk '{ c = $4; sub(/.*\//, "", c) } c == "mds" || c == "mds_stores" || c == "mdworker" || c == "mdflagwriter" || c == "fseventsd"'
}
# spec: tests/lib/parity.sh census_refusals_bar -- census_eperm_lines POS: system.log's lines after POS in which fseventsd, mds, mds_stores, mdworker or mdflagwriter
#   says Operation not permitted
census_eperm_lines() {
  census_log_since "$1" | grep -E '(fseventsd|mds|mds_stores|mdworker|mdflagwriter)\[[0-9]+\]' | grep 'Operation not permitted'
  return 0
}
# spec: tests/parity-test.sh census_refusals_bar_ok -- the bar counts access refusals by fseventsd, mds and mdworker only: mdflagwriter's,
#   mds_stores's and any tagging one (a tag, label, FinderInfo or xattr write: item 7's known gap on ext4, btrfs, xfs and f2fs) are
#   recorded, not counted.
# spec: tests/lib/parity.sh census_refusals_bar -- census_access_refusal: filter: census_eperm_lines' lines that count
census_access_refusal() {
  grep -E '(fseventsd|mds|mdworker)\[[0-9]+\]' | grep -Ev '_kMDItemUserTags|FinderInfo|xattr|[Ll]abel|[Tt]ags'
  return 0
}
# spec: tests/lib/parity.sh census_refusals_bar -- census_naming MP: filter: the lines naming MP or a path in it (MP followed by /, ), :, a quote, a comma or the line's
#   end; so /Volumes/my data never matches /Volumes/my data 3)
census_naming() {
  awk -v m="$1" '{ s = $0; while ((i = index(s, m)) > 0) { c = substr(s, i + length(m), 1)
      if (c == "" || c == "/" || c == ")" || c == ":" || c == "\047" || c == "\"" || c == ",") { print; next }
      s = substr(s, i + 1) } }'
}
# spec: tests/parity-test.sh census_refusals_bar_ok -- on CI, root's fseventsd was refused 15 times, one a
#   linuxfs mount, before cli/linuxfs passed SHARE_OPT (cli/linuxfs share_opt).
# spec: tests/parity-test.sh census_refusals_bar_ok -- census_refusals_bar POS: every linuxfs census mount point (names-mode.txt's) searched in system.log after POS (the
#   census's start, census_log_pos's; read through rotation) for census_eperm_lines naming it. Those census_access_refusal
#   keeps go to refusals-linuxfs.txt, and the rest (item 7's) to refusals-linuxfs-other.txt, recorded. Its mode is
#   census_fsevents_mode's (PARITY_MODE_FSEVENTS_DA). check: ok when refusals-linuxfs.txt is empty, not ok with its lines (and when no mount point was recorded: that proves
#   nothing); record: recorded; anything else not ok
census_refusals_bar() {
  _crb_w="spotlight: no refusals for linuxfs volumes"
  mkdir -p "$OUT/parity"; : >"$OUT/parity/.refusals.$$"
  _crb_e=$OUT/parity/.eperm.$$
  bounded 600 census_eperm_lines "$1" >"$_crb_e" 2>/dev/null
  _crb_n=0
  while IFS= read -r _crb_mp; do
    test -n "$_crb_mp" || continue
    _crb_n=$((_crb_n + 1))
    census_naming "$_crb_mp" <"$_crb_e" >>"$OUT/parity/.refusals.$$"
  done <<EOF
$(sed 's/^[^ ]* //; s/: .*//' "$OUT/parity/names-mode.txt" 2>/dev/null | sort -u)
EOF
  rm -f "$_crb_e"
  sort -u "$OUT/parity/.refusals.$$" | census_access_refusal >"$OUT/parity/refusals-linuxfs.txt"
  sort -u "$OUT/parity/.refusals.$$" | grep -vxF -f "$OUT/parity/refusals-linuxfs.txt" >"$OUT/parity/refusals-linuxfs-other.txt"
  test -s "$OUT/parity/refusals-linuxfs.txt" || sort -u "$OUT/parity/.refusals.$$" >"$OUT/parity/refusals-linuxfs-other.txt"
  rm -f "$OUT/parity/.refusals.$$"
  _crb_k=$(grep -c . "$OUT/parity/refusals-linuxfs.txt") _crb_o=$(grep -c . "$OUT/parity/refusals-linuxfs-other.txt")
  _crb_s="$_crb_k lines, $_crb_n linuxfs mount points searched, system.log since the census began; $_crb_o others recorded"
  census_fsevents_mode
  case $CFM in
  record) echo "# recorded $_crb_w ($_crb_s)" ;;
  check)
    if test "$_crb_n" -eq 0; then notok "$_crb_w: no linuxfs census mount to search for, so this proves nothing"; return 1; fi
    if test "$_crb_k" -eq 0; then ok "$_crb_w ($_crb_s)"; return 0; fi
    notok "$_crb_w ($_crb_s)"; head -n 20 "$OUT/parity/refusals-linuxfs.txt" | sed 's/^/# /'; return 1 ;;
  *) notok "$_crb_w"; echo "parity: $CFM_VAR is '$CFM', not record or check"; return 1 ;;
  esac
}
# spec: tests/lib/parity.sh census_spotlight -- census_refresh MP: a Finder window on MP/refresh (made empty), awaited (census_await), a file made there from the
#   shell, 3 s, then Finder's count of its items and a screenshot (refresh)
census_refresh() {
  rm -rf "$1/refresh"; mkdir "$1/refresh" || return 1
  census_osa "tell application \"Finder\" to open (POSIX file \"$1/refresh\" as alias)"
  if test "$1" = "$PARITY_CTL_MP"; then _crf_n=hfs; else _crf_n=$PARITY_FS; fi
  census_awaited refresh "$_crf_n" "$(census_await_window "$1/refresh")"
  echo new >"$1/refresh/new.txt" || return 1
  sleep 3
  bounded 300 "$AQUA" osascript -e 'tell application "Finder" to count items of (target of front Finder window)' 2>&1 </dev/null; _crf_rc=$?
  if test "$1" = "$PARITY_CTL_MP"; then census_shot refresh hfs; else census_shot refresh fs; fi
  census_osa 'tell application "Finder" to close every window'
  return "$_crf_rc"
}
# spec: tests/lib/parity.sh census_spotlight -- census_privacy_shot STEP: the Spotlight pane's Privacy tab, photographed for both sides (it lists every volume)
census_privacy_shot() {
  census_osa 'tell application "System Preferences"' 'activate' 'reveal anchor "privacy" of pane id "com.apple.preference.spotlight"' 'end tell'
  census_awaited "$1" both "$census_await_pane"
  census_pause 1
  census_shot "$1" hfs; census_shot "$1" fs
  census_osa 'tell application "System Preferences" to quit'
}

# spec: tests/parity-test.sh census_index_on_plain -- on CI, sudo mdutil -i on failed -400 ("unknown
#   indexing state") on the HFS+ control too, and its system.log no longer covered that minute: the cause is not in its
#   evidence. census_index_on MP: sudo mdutil -i on MP; when it says -400, mdutil -E MP (the
#   volume's store erased and rebuilt) and -i on once more, each headed: an HFS+ control only, never a linuxfs volume
census_index_on() {
  echo "== sudo -n mdutil -i on $1"; _cio=$(bounded 300 sudo -n mdutil -i on "$1" 2>&1 </dev/null); _cio_rc=$?
  printf '%s\n' "$_cio"; echo "== status $_cio_rc"
  case $_cio in *'(-400)'*) ;; *) return "$_cio_rc" ;; esac
  echo "== sudo -n mdutil -E $1"; bounded 300 sudo -n mdutil -E "$1" 2>&1 </dev/null; echo "== status $?"
  echo "== sudo -n mdutil -i on $1, again"; bounded 300 sudo -n mdutil -i on "$1" 2>&1 </dev/null; echo "== status $?"
}
# spec: tests/lib/parity.sh census_spotlight_steps -- census_spotlight_diag LINE: Spotlight's own state, for why an external volume cannot be indexed: the boot volume's
#   indexing, every volume's, mds's launchd job, the root volume's store and never-index marker, its VolumeConfiguration
#   (the Privacy list), the pair's mount lines (their flags), and system.log's Spotlight lines since LINE
census_spotlight_diag() {
  echo "== mdutil -s /"; bounded 300 mdutil -s / 2>&1 </dev/null
  echo "== mdutil -sa"; bounded 300 mdutil -sa 2>&1 </dev/null
  echo "== sudo -n launchctl list com.apple.metadata.mds"; bounded 300 sudo -n launchctl list com.apple.metadata.mds 2>&1 </dev/null
  echo "== sudo -n ls -la /.Spotlight-V100 /.metadata_never_index"; bounded 300 sudo -n ls -la /.Spotlight-V100 /.metadata_never_index 2>&1 </dev/null
  echo "== sudo -n plutil -p /.Spotlight-V100/VolumeConfiguration.plist"; bounded 300 sudo -n plutil -p /.Spotlight-V100/VolumeConfiguration.plist 2>&1 </dev/null
  echo "== mount, the pair's lines"; bounded 100 mount 2>&1 </dev/null | grep -F -e " on $PARITY_CTL_MP (" -e " on $PARITY_FS_MP ("
  echo "== system.log since the attach: mds, mdworker, mdutil, Spotlight"; census_log_since "$1" | grep -E 'mds|mdworker|mdutil|Spotlight' | tail -n 100
  return 0
}

# spec: tests/parity-test.sh census_index_mode_record -- census_index_mode MP: after census_index_on, whether the indexing steps are
#   checked: CS_INDEX_MODE check when PARITY_MODE_SPOTLIGHT is check and mdutil -s MP (the HFS+ control) says indexing is enabled, else
#   record; CS_INDEX_WHY says why. Root's mds is refused on a DiskArbitration volume as root's fseventsd is, so the indexing steps are
#   recorded too while PARITY_MODE_FSEVENTS_DA is record (it is check: root mounts them now)
census_index_mode() {
  _cim=$(bounded 300 mdutil -s "$1" 2>&1 </dev/null | parity_norm "$1" "" | tr '\n\t' '  ' | sed 's/  */ /g; s/^ //; s/ $//')
  if test "${PARITY_MODE_SPOTLIGHT:-record}" != check; then CS_INDEX_MODE=record CS_INDEX_WHY="PARITY_MODE_SPOTLIGHT is ${PARITY_MODE_SPOTLIGHT:-record}"
  elif printf '%s\n' "$_cim" | grep -q 'Indexing enabled'; then
    CS_INDEX_MODE=check CS_INDEX_WHY="indexing is on for the HFS+ control"
    if test "$PARITY_MODE_FSEVENTS_DA" = record; then
      CS_INDEX_MODE=record CS_INDEX_WHY="$CS_INDEX_WHY, but root's mds is not let into a DiskArbitration volume until the mount daemon (PARITY_MODE_FSEVENTS_DA is record)"
    fi
  else CS_INDEX_MODE=record CS_INDEX_WHY="indexing could not be turned on for the HFS+ control (mdutil -s: $_cim)"; fi
}
CS_INDEX_MODE=record
# spec: tests/parity-test.sh census_spot_parity_index -- census_spot_parity index|da|fsevents|record|check WHAT CMD...: parity WHAT with PARITY_MODE_SPOTLIGHT as CS_INDEX_MODE (index:
#   an indexing step), as PARITY_MODE_SPOTLIGHT_DA while CS_INDEX_MODE is check (da: an indexing step the mount's name decides; record
#   otherwise), as census_fsevents_mode's (fsevents: a step that needs root's fseventsd let in), as record, or as it is (check),
#   then as it was
census_spot_parity() {
  csp_m=$PARITY_MODE_SPOTLIGHT
  case $1 in
  index) PARITY_MODE_SPOTLIGHT=$CS_INDEX_MODE ;;
  da) if test "$CS_INDEX_MODE" = check; then PARITY_MODE_SPOTLIGHT=$PARITY_MODE_SPOTLIGHT_DA; else PARITY_MODE_SPOTLIGHT=record; fi ;;
  fsevents) census_fsevents_mode
    case $CFM in record|check) PARITY_MODE_SPOTLIGHT=$CFM ;;
    *) notok "parity $2"; echo "parity: $CFM_VAR is '$CFM', not record or check"; return 1 ;;
    esac ;;
  record) PARITY_MODE_SPOTLIGHT=record ;;
  esac
  shift; parity "$@"; csp_rc=$?
  PARITY_MODE_SPOTLIGHT=$csp_m
  return "$csp_rc"
}

# spec: tests/lib/parity.sh census_spotlight -- census_spotlight_steps FS PASS NAME LINE: item 5's steps on the current pair, after sudo mdutil -i on for the HFS+
#   control alone (index-on, census_index_on), and census_index_mode (said, and in spotlight.FS.PASS.index-mode.txt);
#   NAME is the file mdfind looks for, LINE system.log's length at the attach; Spotlight's own state in
#   spotlight.FS.PASS.diagnosis.txt. .fseventsd takes PARITY_MODE_FSEVENTS_DA (census_fsevents_mode); the refusals recorded
#   (census_refusals_bar is their bar)
census_spotlight_steps() {
  _ss_t=spotlight.$1.$2
  # spec: tests/lib/parity.sh census_spotlight -- the guest leaves external volumes unindexed ("unknown indexing state"), so HFS+'s control is asked to be indexed
  census_hfs_only "$_ss_t.index-on" census_index_on @MP@
  census_index_mode "$PARITY_CTL_MP"
  echo "$CS_INDEX_MODE: $CS_INDEX_WHY" >"$OUT/parity/$_ss_t.index-mode.txt"
  if test "$CS_INDEX_MODE" = check; then _ss_m=checked; else _ss_m=recorded; fi
  echo "# $_ss_t: the indexing steps are $_ss_m: $CS_INDEX_WHY"
  census_spotlight_diag "$4" >"$OUT/parity/$_ss_t.diagnosis.txt" 2>&1
  census_spot_parity da "$_ss_t.mdutil" mdutil -s @MP@
  census_bound $((PARITY_SPOT_SECS * 10 + 400)) census_spot_parity index "$_ss_t.mdfind" census_mdfind @MP@ "$3" "$OUT/parity/$_ss_t.mdfind-seconds.txt"
  census_spot_parity index "$_ss_t.store" census_dirs @MP@ .Spotlight-V100
  census_spot_parity fsevents "$_ss_t.fseventsd" census_dirs @MP@ .fseventsd
  census_spot_parity record "$_ss_t.refusals" census_refusals "$4" @MP@
  census_log_since "$4" | grep -E "$census_refusal_re" | census_refusal_uids >"$OUT/parity/$_ss_t.refusals-all.txt"
  census_md_users >"$OUT/parity/$_ss_t.processes.txt"
  for _ss_m in "$PARITY_CTL_MP" "$PARITY_FS_MP"; do echo "== sudo lsof $_ss_m"; bounded 900 sudo -n lsof "$_ss_m" 2>&1 </dev/null; done >"$OUT/parity/$_ss_t.lsof.txt"
}

# spec: tests/parity-test.sh census_fsevents_wait_there -- census_fsevents_wait MP...: until MP/.fseventsd exists on every MP, up to 5 s (once a second); 1 when it never did
census_fsevents_wait() {
  _cfw_k=0
  while :; do
    _cfw_a=1
    for _cfw_m; do test -e "$_cfw_m/.fseventsd" || _cfw_a=; done
    test -z "$_cfw_a" || return 0
    test "$_cfw_k" -lt 5 || return 1
    _cfw_k=$((_cfw_k + 1)); sleep 1
  done
}
# spec: tests/parity-test.sh census_spotlight_mode -- census_spotlight FS: item 5, twice on fresh copies: read-write HFS+ against FS; then attach -readonly HFS+ against FS
#   with ReadOnly on (the file mdfind looks for is made first, read-write). Each pass records census_spotlight_steps,
#   Finder's refresh (read-write only), then sudo mdutil -i off, a remount, mdutil -s and the Privacy pane; the indexing
#   steps checked or recorded as census_index_mode found in the pass.
census_spotlight() {
  sp_fs=$1
  census_sysctl "spotlight-$sp_fs"
  sp_c=$(parity_control hfs) || { echo "# census_spotlight $sp_fs: no HFS+ control"; return 1; }
  for sp_pass in rw ro; do
    sp_h=$(census_copy "$sp_c" "spotlight-hfs-$sp_fs-$sp_pass") && sp_i=$(census_copy "$W/img/$sp_fs.img" "spotlight-$sp_fs-$sp_pass") ||
      { echo "# census_spotlight $sp_fs: no images"; return 1; }
    sp_name=parity-spot-$$-$sp_pass sp_ro=
    if test "$sp_pass" = ro; then
      census_pair_up "$sp_h" "$sp_i" "$sp_fs" || { echo "# census_spotlight $sp_fs ro: cannot attach both to make the file"; continue; }
      echo spot >"$PARITY_CTL_MP/$sp_name"; echo spot >"$PARITY_FS_MP/$sp_name"
      # spec: tests/parity-test.sh census_spotlight_mode -- the ro pass's .fseventsd parity needs fseventsd to have acted during this read-write mount
      bounded 70 census_fsevents_wait "$PARITY_CTL_MP" "$PARITY_FS_MP" ||
        echo "# census_spotlight $sp_fs ro: .fseventsd not on both volumes 5 s after the read-write mount"
      census_pair_down || { echo "# census_spotlight $sp_fs ro: $PARITY_FS_DISK is still attached"; continue; }
      bounded 600 "$L" prefs ReadOnly on </dev/null; sp_ro=readonly
    fi
    sp_log=$(census_log_pos)
    if census_pair_up "$sp_h" "$sp_i" "$sp_fs" $sp_ro; then
      test "$sp_pass" = ro || census_spot_parity record "spotlight.$sp_fs.rw.create" sh -c 'echo spot > "$1/$2"' _ @MP@ "$sp_name"
      census_spotlight_steps "$sp_fs" "$sp_pass" "$sp_name" "${sp_log:-0}"
      # spec: tests/lib/parity.sh census_refresh -- census_refresh's worst: four 30 s bounds (open, count, shot, close), the window's wait 17 and a 3 s pause
      test "$sp_pass" = ro || census_bound 1500 census_spot_parity index "spotlight.$sp_fs.rw.refresh" census_refresh @MP@
      census_spot_parity da "spotlight.$sp_fs.$sp_pass.privacy-off" sudo -n mdutil -i off @MP@
      if census_remount_pair "$sp_h" "$sp_i" $sp_ro; then
        census_spot_parity da "spotlight.$sp_fs.$sp_pass.privacy-remount" mdutil -s @MP@
        if test "$sp_pass" = rw; then census_privacy_shot privacy; else census_privacy_shot privacy-ro; fi
        census_pair_down
      fi
    else echo "# census_spotlight $sp_fs $sp_pass: cannot attach both volumes"; fi
    test "$sp_pass" = rw || bounded 600 "$L" prefs ReadOnly off </dev/null
  done
}

# spec: tests/parity-test.sh census_before_login_mdutil -- census_before_login MP: before login, mdutil -s and .fseventsd for the mount at MP (record-only), into
#   $OUT/parity/spotlight.before-login.txt
census_before_login() {
  mkdir -p "$OUT/parity" || return 1
  {
    echo "== mdutil -s"; bounded 300 mdutil -s "$1" 2>&1 </dev/null; echo "== status $?"
    if bounded 100 test -e "$1/.fseventsd"; then echo ".fseventsd: yes"; else echo ".fseventsd: no"; fi
  } | parity_norm "$1" "" >"$OUT/parity/spotlight.before-login.txt"
  echo "# recorded spotlight.before-login: $(tr '\n' ' ' <"$OUT/parity/spotlight.before-login.txt")"
}

# spec: tests/lib/parity.sh census_finder -- Finder presentation
# spec: tests/lib/parity.sh census_finder_props -- census_space MP WHEN: a record of MP's space at WHEN: df -k's size, used and available, and du -sk of .Spotlight-V100 and
#   .fseventsd (mds's and fseventsd's own, so as root), in one sudo bounded at 5 s. Finder's free space on ext4 and xfs is
#   20 MiB short of df's (census_finder_free): a df that drops when Finder asks, or what those two hold, says where it goes
census_space() {
  _cs_o=$(bounded 50 sudo -n sh -c 'df -P -k "$1" 2>&1 | awk "NR == 2 { print \"df\", \$2, \$3, \$4 }"
    for d in .Spotlight-V100 .fseventsd; do printf "du %s: %s\n" "$d" "$(du -sk "$1/$d" 2>&1 | cut -f 1 | tr "\n" " ")"; done' _ "$1" 2>&1 </dev/null)
  echo "-- $2: df -k (size, used, available): $(printf '%s\n' "$_cs_o" | sed -n 's/^df //p')"
  for _cs_d in .Spotlight-V100 .fseventsd; do
    echo "-- $2: du -sk $_cs_d: $(printf '%s\n' "$_cs_o" | sed -n "s/^du $_cs_d: //p")"
  done
}
# spec: tests/parity-test.sh census_finder_props_no_ignore -- census_finder_props MP RAW-FILE: Finder's ejectable, local volume and ignore privileges, and whether its capacity and
#   free space match df -k's; the raw values (and format) are appended to RAW-FILE, with census_space before and after
#   Finder's query
census_finder_props() {
  { echo "== $1"; census_space "$1" "before Finder's query"; } >>"$2"
  _fp_o=$("$AQUA" osascript -e 'tell application "Finder"' -e "set d to disk of (POSIX file \"$1\" as alias)" \
    -e 'set o to {ejectable of d, local volume of d, ignore privileges of d, capacity of d, free space of d, format of d}' \
    -e 'end tell' -e "set AppleScript's text item delimiters to \"|\"" -e 'return o as text' 2>&1 </dev/null); _fp_rc=$?
  _fp_df=$(df -P -k "$1" 2>&1 | awk 'NR == 2 { print $2, $4 }')
  { echo "Finder (ejectable|local volume|ignore privileges|capacity|free space|format): $_fp_o"; echo "df -k (size, available): $_fp_df"
    census_space "$1" "after Finder's query"; } >>"$2"
  if test "$_fp_rc" -ne 0; then echo "Finder: $_fp_o"; return "$_fp_rc"; fi
  # spec: tests/parity-test.sh census_finder_props_no_ignore -- (ignore privileges and free space are records of their own, census_finder_ignore's and census_finder_free's)
  printf '%s\n' "$_fp_o" | awk -F'|' -v df="$_fp_df" '{
    n = split(df, k, " "); c = $4 + 0
    print "ejectable: " $1; print "local volume: " $2
    d = c - k[1] * 1024; if (d < 0) d = -d; print "capacity equals df -k size (within 1 KiB): " (n == 2 && d < 1024 ? "yes" : "no")
  }'
}
# spec: tests/parity-test.sh census_finder_free_recorded -- census_finder_free MP RAW-FILE: Finder's free space for MP
#   against df -k's available, from what census_finder_props put in RAW-FILE: Finder shows (f_bavail - 1) x f_bsize - 20 MiB on
#   ext4 and xfs (seen on CI), cause unknown, lklfuse_statfs exact. An open question, so a record of its own,
#   against df -k and, by its two sides, against HFS+; census_space's df/du
#   records beside it say whose the 20 MiB are
census_finder_free() {
  awk -v m="$1" '$0 == "== " m { p = 1; next } /^== / { p = 0 }
    p && /^Finder \(/ { sub(/^[^:]*: /, ""); split($0, a, "|"); f = a[5] + 0; got = 1 }
    p && /^df -k \(size, available\): / { sub(/^[^:]*: /, ""); n = split($0, k, " "); av = k[2] * 1024 }
    END {
      if (!got || n != 2) { print "free space: unknown (Finder or df -k gave none)"; exit }
      d = f - av; printf "free space equals df -k available (within 1 MiB): %s\n", (d < 1048576 && d > -1048576 ? "yes" : "no")
      printf "Finder free space minus df -k available: %.0f bytes\n", d
    }' "$2"
}
# spec: tests/parity-test.sh census_finder_ignore_recorded -- census_finder_ignore MP RAW-FILE: Finder's ignore privileges for MP, from what
#   census_finder_props put in RAW-FILE (no second question to Finder). HFS+ says true; a linuxfs volume false, since mount_macfuse has no
#   noowners and the kext never sets MNT_IGNORE_OWNERSHIP: macFUSE's to change, so a record of its own, never part of the checked properties
census_finder_ignore() {
  awk -v m="$1" '$0 == "== " m { p = 1; next } /^== / { p = 0 } p && /^Finder \(/ { sub(/^[^:]*: /, ""); split($0, a, "|"); print "ignore privileges: " a[3]; exit }' "$2"
}
# spec: tests/lib/parity.sh census_du_fields_dev -- census_du_fields MP|DEVICE: the fields 10.9's diskutil info prints that bear on Finder's presentation (it has no
#   Removable Media or Device Location): Protocol, Read-Only Media, Ejectable, Whole and Internal
# platform: guarded macOS-only call -- the census runs it on the Mac; parity-test.sh, against its stub diskutil first on PATH
census_du_fields() { diskutil info "$1" 2>&1 </dev/null | grep -E '^ *(Protocol|Read-Only Media|Ejectable|Whole|Internal):' | sed 's/^ *//; s/:  */: /'; }
# spec: tests/lib/parity.sh census_du_fields_dev -- census_side_dev MP: the device of the pair's volume mounted at MP (diskutil info MP says nothing on linuxfs)
census_side_dev() { if test "$1" = "$PARITY_CTL_MP"; then echo "$PARITY_CTL_DEV"; else echo "$PARITY_FS_DEV"; fi; }
# spec: tests/lib/parity.sh census_finder -- census_du_fields_dev MP: census_du_fields of the device of the volume at MP
census_du_fields_dev() { census_du_fields "$(census_side_dev "$1")"; }
# spec: tests/lib/parity.sh census_finder -- census_du_raw FILE: the whole of diskutil info, by mount point and by device, for each side of the pair, into FILE
census_du_raw() {
  for _cdr_m in "$PARITY_CTL_MP" "$PARITY_FS_MP"; do
    for _cdr_a in "$_cdr_m" "$(census_side_dev "$_cdr_m")"; do
      echo "== diskutil info $_cdr_a"; bounded 300 diskutil info "$_cdr_a" 2>&1 </dev/null; echo "== status $?"
    done
  done >"$1"
}
# platform: FinderInfo with kHasCustomIcon (0x0400) in fdFlags, bytes 8 and 9 of the 32
census_finderinfo_icon=0000000000000000040000000000000000000000000000000000000000000000
# spec: tests/lib/parity.sh census_shot -- census_volume_icon MP [ICNS]: ICNS (default PARITY_ICNS) as MP/.VolumeIcon.icns, and the root's FinderInfo custom-icon flag
#   set, read back
census_volume_icon() {
  cp "${2:-$PARITY_ICNS}" "$1/.VolumeIcon.icns" && xattr -wx com.apple.FinderInfo "$census_finderinfo_icon" "$1"; _vi_rc=$?
  echo "cp .VolumeIcon.icns and xattr -wx com.apple.FinderInfo: exit $_vi_rc"
  echo "FinderInfo: $(xattr -px com.apple.FinderInfo "$1" 2>&1 | tr -s ' \n' '  ')"
  return "$_vi_rc"
}
# spec: tests/lib/parity.sh census_finder -- census_finder_view SIDE STEP open|info: a Finder window (open) or Get Info window (info) on SIDE's volume, awaited
#   (census_await) and 1 s more, the screenshot STEP, and every window closed
census_finder_view() {
  if test "$1" = hfs; then _fv_m=$PARITY_CTL_MP _fv_n=hfs; else _fv_m=$PARITY_FS_MP _fv_n=$PARITY_FS; fi
  if test "$3" = info; then _fv_v="open information window of (disk of (POSIX file \"$_fv_m\" as alias))" _fv_a=$census_await_info
  else _fv_v="open (POSIX file \"$_fv_m\" as alias)" _fv_a=$(census_await_window "$_fv_m"); fi
  census_osa 'tell application "Finder"' 'activate' "$_fv_v" 'end tell'
  census_awaited "$2" "$_fv_n" "$_fv_a"
  census_pause 1
  census_shot "$2" "$1"
  census_osa 'tell application "Finder" to close every window'
}
# spec: tests/lib/parity.sh census_finder -- census_desktop true|false STEP: ShowExternalHardDrivesOnDesktop set, Finder restarted, the Desktop photographed
census_desktop() {
  bounded 300 "$AQUA" defaults write com.apple.finder ShowExternalHardDrivesOnDesktop -bool "$1" >/dev/null 2>&1 </dev/null
  census_finder_restart
  census_shot "$2" hfs; census_shot "$2" fs
}

# spec: tests/parity-test.sh census_finder_gpt -- census_finder FS: item 6 on the HFS+ control against FS: the sidebar and Get Info, photographed for each (and item 2's
#   Get Info of FS alone, getinfo-format, after a Finder restart); Finder's
#   properties against df -k (raw values in finder.FS.raw.txt, with census_space before and after Finder's query and
#   beside each getinfo shot); diskutil info's fields by mount point and by device (the
#   whole of it in finder.FS.diskutil-info-raw.txt); a custom .VolumeIcon.icns
#   (Get Info photographed as icon); the Desktop with external disks shown and hidden. ShowExternalHardDrivesOnDesktop
#   is put back as it was.
census_finder() {
  cf_fs=$1
  census_sysctl "finder-$cf_fs"
  # spec: tests/parity-test.sh census_finder_gpt -- the control is GPT-partitioned (diskutil's Whole: No), so FS's GPT-wrapped image from IN (Whole: No too), when
  #   IN has it; else the bare image, and why Whole may differ, said
  cf_gz=${IN:-}/gpt-$cf_fs.img.gz
  if test -f "$cf_gz"; then echo "# census_finder $cf_fs: IN's gpt-$cf_fs.img.gz, partitioned as the HFS+ control is"
  else echo "# census_finder $cf_fs: no gpt-$cf_fs.img.gz in IN, so the bare image: diskutil's Whole differs from the partitioned control's"; cf_gz=; fi
  cf_c=$(parity_control hfs) && cf_h=$(census_copy "$cf_c" "finder-hfs-$cf_fs") &&
    if test -n "$cf_gz"; then cf_i=$(census_unpack "$cf_gz" "finder-$cf_fs"); else cf_i=$(census_copy "$W/img/$cf_fs.img" "finder-$cf_fs"); fi ||
    { echo "# census_finder $cf_fs: no images"; return 1; }
  census_pair_up "$cf_h" "$cf_i" "$cf_fs" || { echo "# census_finder $cf_fs: cannot attach both volumes"; return 1; }
  cf_old=$(bounded 300 "$AQUA" defaults read com.apple.finder ShowExternalHardDrivesOnDesktop 2>/dev/null </dev/null)
  for cf_s in hfs fs; do census_finder_view "$cf_s" sidebar open; done
  : >"$OUT/parity/finder.$cf_fs.raw.txt"
  parity "finder.$cf_fs.properties" census_finder_props @MP@ "$OUT/parity/finder.$cf_fs.raw.txt"
  census_record "finder.$cf_fs.ignore-privileges" census_finder_ignore @MP@ "$OUT/parity/finder.$cf_fs.raw.txt"
  census_record "finder.$cf_fs.free-space" census_finder_free @MP@ "$OUT/parity/finder.$cf_fs.raw.txt"
  parity "finder.$cf_fs.diskutil-info" census_du_fields @MP@
  parity "finder.$cf_fs.diskutil-info-dev" census_du_fields_dev @MP@
  census_du_raw "$OUT/parity/finder.$cf_fs.diskutil-info-raw.txt"
  # spec: tests/parity-test.sh census_finder_gpt -- Finder, restarted first (it reads the bundles'
  #       FSNames when it starts), shows FS's Get Info: its Format line must be the FSName, which proves the fssubtype
  census_finder_restart
  census_finder_view fs getinfo-format info
  for cf_s in hfs fs; do
    census_finder_view "$cf_s" getinfo info
    if test "$cf_s" = hfs; then cf_m=$PARITY_CTL_MP; else cf_m=$PARITY_FS_MP; fi
    { echo "== $cf_m"; census_space "$cf_m" "beside Get Info"; } >>"$OUT/parity/finder.$cf_fs.raw.txt"
  done
  if test "$cf_fs" = apfs; then echo "# census_finder apfs: read-only, so no .VolumeIcon.icns of its own: no volumeicon step"
  else parity "finder.$cf_fs.volumeicon" census_volume_icon @MP@; fi
  census_desktop true desktop-on
  for cf_s in hfs fs; do census_finder_view "$cf_s" icon info; done
  census_desktop false desktop-off
  case $cf_old in
  1) set -- write com.apple.finder ShowExternalHardDrivesOnDesktop -bool true ;;
  0) set -- write com.apple.finder ShowExternalHardDrivesOnDesktop -bool false ;;
  *) set -- delete com.apple.finder ShowExternalHardDrivesOnDesktop ;;
  esac
  bounded 300 "$AQUA" defaults "$@" >/dev/null 2>&1 </dev/null
  census_finder_restart
  census_pair_down
}

# spec: tests/lib/parity.sh census_trash_tags_case -- Trash, tags and labels, case-sensitivity
# spec: tests/parity-test.sh census_trash_delete_kinds -- census_trash_delete MP: MP/trash-me made, then deleted by Finder (census_finder_ask: a "delete immediately?" dialog
#   leaves osascript waiting, photographed as trash-delete)
#   Finder's answer is printed without the kinds it names each item by (document file, folder, item, disk): on HFS+
#   .Trashes is d-wx-wx-wt (Apple's mode for it, census_trashes_dir's record), so Finder names 501 an item; where the file went is
#   what is compared. Finder's own answer goes to trash.FS.finder-delete-raw.txt, each side's headed by its mount point
census_trash_delete() {
  echo trash >"$1/trash-me" || return 1
  mkdir -p "$W/census" "$OUT/parity"
  census_finder_ask trash-delete "$1" "tell application \"Finder\" to delete (POSIX file \"$1/trash-me\" as alias)" >"$W/census/trash-delete.out" 2>&1
  _ctd_rc=$?
  { echo "== $1"; cat "$W/census/trash-delete.out"; } >>"$OUT/parity/trash.$PARITY_FS.finder-delete-raw.txt"
  sed -E 's/^(document file|folder|item) //; s/ of (document file|folder|item|disk) / of /g' "$W/census/trash-delete.out"
  rm -f "$W/census/trash-delete.out"
  return "$_ctd_rc"
}
# spec: tests/parity-test.sh census_trashes_uid_only -- census_trashes MP UID: .Trashes/UID (the user's own trash): its mode, owner and group, then what it holds, less
#   Finder's .DS_Store and ._ files, which noappledouble keeps off a linuxfs volume (linuxfs always mounts with noappledouble)
census_trashes() {
  if test -e "$1/.Trashes/$2"; then stat -f '%N %Sp %u:%g' "$1/.Trashes/$2" 2>&1; else echo "$1/.Trashes/$2: absent"; fi
  echo "-- in .Trashes/$2:"; ls -A "$1/.Trashes/$2" 2>&1 | grep -v -e '^\.DS_Store$' -e '^\._'
  return 0
}
# spec: tests/parity-test.sh census_trashes_dir -- census_trashes_dir MP: .Trashes itself, its mode, owner and group: a record (on CI: HFS+'s d-wx-wx-wt was made when the control
#   was erased, a linuxfs volume's by Finder's first delete, drwxrwxrwt: Apple's choice of mode, not linuxfs's)
census_trashes_dir() {
  if test -e "$1/.Trashes"; then stat -f '%N %Sp %u:%g' "$1/.Trashes" 2>&1; else echo "$1/.Trashes: absent"; fi
  return 0
}
# spec: tests/lib/parity.sh census_trash_tags_case -- census_finder_trash: what Finder's Trash holds, every volume's, as POSIX paths (one osascript, bounded at 30 s): before Empty
#   Trash, whether Finder counts the linuxfs volume's .Trashes/<uid> in it (on CI, Empty Trash left it full)
census_finder_trash() {
  bounded 300 "$AQUA" osascript -e 'set o to ""' -e 'tell application "Finder"' -e 'repeat with i in (every item of trash)' \
    -e 'set o to o & (POSIX path of (i as alias)) & linefeed' -e 'end repeat' -e 'end tell' -e 'return o' 2>&1 </dev/null
  echo "== status $?"
}
# platform: a binary plist of the one-tag array ("Parity"), as com.apple.metadata:_kMDItemUserTags holds it (plutil -convert binary1)
census_tag_plist=62706c6973743030a10156506172697479080a0000000000000101000000000000000200000000000000000000000000000011
# spec: tests/lib/parity.sh census_trash_tags_case -- census_tag_set MP: MP/tagged made, given the tag by xattr -wx and the label red (label index 2) by Finder
census_tag_set() {
  echo tagged >"$1/tagged" || return 1
  xattr -wx com.apple.metadata:_kMDItemUserTags "$census_tag_plist" "$1/tagged" 2>&1; echo "tag (xattr -wx): exit $?"
  "$AQUA" osascript -e "tell application \"Finder\" to set label index of (POSIX file \"$1/tagged\" as alias) to 2" 2>&1 </dev/null
  echo "label (Finder): exit $?"
}
# spec: tests/parity-test.sh census_xattrs_sorted -- census_xattrs FILE: FILE's xattrs by name, in order (listxattr's order is each filesystem's own, and Finder's tags and labels
#   do not depend on it; HFS+ lists FinderInfo first), each with its value as xattr -px gives it, on one line
census_xattrs() {
  xattr "$1" 2>&1 | LC_ALL=C sort | while IFS= read -r _cx_n; do
    echo "$_cx_n: $(xattr -px "$_cx_n" "$1" 2>&1 | tr -s ' \n' '  ' | sed 's/^ *//; s/ *$//')"
  done
}
# spec: tests/parity-test.sh census_ttc_oversized_bound -- census_py_xattr FILE N...: setxattr user.parity-big of N bytes on FILE, for each N in order, the attribute removed
#   before each (so each size has the volume's space to itself) and after the last: "N bytes: ok", or its errno and
#   then "stopped at the first refusal" (no larger size is tried). By Python's xattr
#   (10.9's /usr/bin/python has it) or os.setxattr (Python 3 on Linux), as no exec argument carries 1 MiB (10.9's
#   ARG_MAX is 256 KiB). One value is held at a time: memory peaks at the largest N tried.
census_py_xattr='import os, sys
p = sys.argv[1]
try:
    import xattr
    put = lambda v: xattr.setxattr(p, "user.parity-big", v)
    rm = lambda: xattr.removexattr(p, "user.parity-big")
except ImportError:
    s = getattr(os, "setxattr", None)
    put = s and (lambda v: s(p, "user.parity-big", v))
    rm = lambda: os.removexattr(p, "user.parity-big")
def clear():
    try:
        rm()
    except (IOError, OSError, KeyError):   # the 10.9 xattr module raises KeyError when there is none
        pass
for n in sys.argv[2:]:
    n = int(n)
    if not put:
        print("%d bytes: no setxattr in this Python" % n); continue
    clear()
    try:
        v = b"x" * n; put(v); v = None; print("%d bytes: ok" % n)
    except (IOError, OSError) as e:
        print("%d bytes: errno %s (%s)" % (n, e.errno, e.strerror)); print("stopped at the first refusal"); break
    except MemoryError:
        print("%d bytes: no memory for the value in this Python" % n); print("stopped at the first refusal"); break
if put:
    clear()'
# spec: tests/parity-test.sh census_ttc_oversized_bound -- The sizes, ascending. 10.9's VFS caps an xattr at INT32_MAX (XATTR_MAXSIZE in Kernel.framework's sys/xattr.h, checked
#   on a 10.9 box), so HFS+ is bounded by its free space, not a size: 4 MiB was accepted on the dev box. 64 MiB and a
#   byte pass the 64 MiB cap later xnu has, on the control's own space (about 124 MiB free; each size is written
#   alone); 128 MiB is the whole control image, so HFS+ must refuse it (ENOSPC, or whatever it says). Memory: one
#   128 MiB value at most; time: bounded by census_bound in census_trash_tags_case.
PARITY_XATTR_SIZES=${PARITY_XATTR_SIZES:-131072 131073 262144 1048576 4194304 16777216 67108864 67108865 134217728}
# spec: tests/lib/parity.sh census_trash_tags_case -- census_xattr_big MP: census_py_xattr on MP/big-xattr with PARITY_XATTR_SIZES, to find HFS+'s limit and its error
census_xattr_big() {
  echo big >"$1/big-xattr" || return 1
  # shellcheck disable=SC2086  # the sizes are words
  "$PARITY_PYTHON" -c "$census_py_xattr" "$1/big-xattr" $PARITY_XATTR_SIZES 2>&1
}
# spec: tests/parity-test.sh census_ttc_big_said -- an oversized xattr gives ENOSPC, the census records Finder's reaction and
#   HFS+'s, recorded, not gated. census_big_src: once a census, $W/census/big-src, on the boot volume (HFS+), with an xattr
#   parity-big of 256 KiB (ext4's block holds 4): by Python's xattr (10.9's) or os.setxattr (Python 3 on Linux, as user.)
census_py_big='import sys
p = sys.argv[1]
v = b"x" * 262144
try:
    import xattr
    xattr.setxattr(p, "parity-big", v)
except ImportError:
    import os
    os.setxattr(p, "user.parity-big", v)'
# spec: tests/parity-test.sh census_big_src_fails -- big-src.ok marks the xattr made; a failure leaves no big-src for a later call to reuse
census_big_src() {
  test -f "$W/census/big-src.ok" && test -f "$W/census/big-src" && return 0
  rm -f "$W/census/big-src" "$W/census/big-src.ok"
  if mkdir -p "$W/census" && echo big >"$W/census/big-src" &&
    bounded 300 "$PARITY_PYTHON" -c "$census_py_big" "$W/census/big-src" </dev/null; then : >"$W/census/big-src.ok"
  else rm -f "$W/census/big-src"; return 1; fi
}
# spec: tests/lib/parity.sh census_trash_tags_case -- census_finder_copy MP: Finder duplicates big-src onto MP (census_finder_ask: a dialog photographed as oversized-finder), then
#   what landed: the copy's size and its xattrs' names and sizes, and the copy is removed
census_finder_copy() {
  census_finder_ask oversized-finder "$1" "tell application \"Finder\" to duplicate (POSIX file \"$W/census/big-src\" as alias) to (POSIX file \"$1\" as alias) with replacing"
  echo "Finder's duplicate: exit $?"
  if test -e "$1/big-src"; then
    echo "big-src on $1: $(wc -c <"$1/big-src" | tr -d ' ') bytes"
    xattr "$1/big-src" 2>&1 | LC_ALL=C sort | while IFS= read -r _cfc_n; do echo "xattr $_cfc_n: $(xattr -p "$_cfc_n" "$1/big-src" 2>&1 | wc -c | tr -d ' ') bytes"; done
  else echo "big-src on $1: none"; fi
  rm -f "$1/big-src"
  return 0
}
census_py_pathconf='import os, sys
try:
    print("pathconf(_PC_CASE_SENSITIVE) = %d" % os.pathconf(sys.argv[1], 11))
except (IOError, OSError) as e:
    print("errno " + str(e.errno))'

# spec: tests/lib/parity.sh census_trash_tags_case -- census_case_bar FS: pathconf(_PC_CASE_SENSITIVE) on FS's volume, read from
#   case.FS.pathconf.FS.txt, is 1 (case-sensitive, as HFSX) for ext4, btrfs, xfs, f2fs and NTFS, and 0 (case-insensitive, as HFS+) for the
#   APFS image (mkapfs's default: patch 0014's nocase); checked when PARITY_MODE_CASE is check, else only recorded
census_case_bar() {
  if test "$1" = apfs; then _ccb_w=0 _ccb_l="0, case-insensitive like HFS+"; else _ccb_w=1 _ccb_l="1, case-sensitive like HFSX"; fi
  _ccb_g=$(sed -n 's/^pathconf(_PC_CASE_SENSITIVE) = //p' "$OUT/parity/case.$1.pathconf.$1.txt" 2>/dev/null)
  if test "$PARITY_MODE_CASE" != check; then echo "# recorded census $1: pathconf(_PC_CASE_SENSITIVE) is ${_ccb_g:-unknown}"
  elif test "$_ccb_g" = "$_ccb_w"; then ok "census $1: pathconf(_PC_CASE_SENSITIVE) is $_ccb_l"
  else notok "census $1: pathconf(_PC_CASE_SENSITIVE) is $_ccb_l (it is ${_ccb_g:-unknown})"; fi
}
# spec: tests/lib/parity.sh census_trash_tags_case -- census_case FS PAIRED-WITH WHAT: the case step: parity WHAT of pathconf, checked when FS matches the control it is paired with
#   (hfs or hfsx: the case-sensitive filesystems match HFSX, case-insensitive APFS matches HFS+), else recorded
census_case() {
  if test "$1" = apfs; then _cc_m=hfs; else _cc_m=hfsx; fi
  if test "$2" = "$_cc_m"; then parity "$3" "$PARITY_PYTHON" -c "$census_py_pathconf" @MP@
  else census_record "$3" "$PARITY_PYTHON" -c "$census_py_pathconf" @MP@; fi
}
# spec: tests/parity-test.sh census_ttc_apfs_fixture -- the APFS fixture's tagged file (osx.N on Linux) is
#   checked once the maintainer regenerates enc.img with make-apfs-fixtures.sh (tests/fixtures/apfs/tagged.txt arrives with it);
#   until then it stays a record, said in tags.apfs.fixture.txt
PARITY_APFS_TAGGED=${PARITY_APFS_TAGGED:-$PARITY_LIB/../fixtures/apfs/tagged.txt}
census_apfs_tagged() {
  mkdir -p "$OUT/parity"
  if test -f "$PARITY_APFS_TAGGED"; then
    echo "tests/fixtures/apfs/tagged.txt: present: the regenerated fixture has arrived; its tagged file is not read by the census yet: only this line is recorded" >"$OUT/parity/tags.apfs.fixture.txt"
  else
    echo "tests/fixtures/apfs/tagged.txt: absent: enc.img is not regenerated yet (make-apfs-fixtures.sh needs macOS 10.13 or later), so the APFS tag mapping (osx.N) is recorded, not checked" >"$OUT/parity/tags.apfs.fixture.txt"
  fi
  echo "# recorded tags.apfs.fixture: $(cat "$OUT/parity/tags.apfs.fixture.txt")"
}

# spec: tests/parity-test.sh census_ttc_case_bar -- census_trash_tags_case FS: item 7 on the HFS+ control against FS. Trash: Finder's delete (trash-delete photographed),
#   .Trashes/<uid> (and .Trashes itself, a record), what Finder's Trash holds (trash.FS.finder-trash.txt), then empty trash (once:
#   it empties every volume; trash.FS.empty-trash.txt) and what is left. Tags: a tag and a label, their xattrs by name, again
#   after a remount; the oversized xattr and Finder's copy of one (records). Case: pathconf against HFS+ (case.FS.pathconf) and
#   against HFSX (case.FS.pathconf-hfsx, whose .hfs.txt is HFSX's), the one FS matches checked (census_case), and census_case_bar.
#   APFS is read-only: the case step alone, and the fixture's tagged file said (census_apfs_tagged).
census_trash_tags_case() {
  tt_fs=$1 tt_uid=$(id -u)
  census_sysctl "trash-$tt_fs"
  tt_c=$(parity_control hfs) && tt_cx=$(parity_control hfsx) && tt_h=$(census_copy "$tt_c" "trash-hfs-$tt_fs") &&
    tt_x=$(census_copy "$tt_cx" "trash-hfsx-$tt_fs") && tt_i=$(census_copy "$W/img/$tt_fs.img" "trash-$tt_fs") ||
    { echo "# census_trash_tags_case $tt_fs: no images"; return 1; }
  census_pair_up "$tt_h" "$tt_i" "$tt_fs" || { echo "# census_trash_tags_case $tt_fs: cannot attach both volumes"; return 1; }
  if test "$tt_fs" = apfs; then
    echo "# census_trash_tags_case apfs: read-only, so the case step alone"
    census_apfs_tagged
  else
    # spec: tests/lib/parity.sh census_finder_ask -- census_finder_ask's worst, 160 s (see it)
    census_bound 1600 parity "trash.$tt_fs.finder-delete" census_trash_delete @MP@
    if grep -q '^osascript still waiting' "$OUT/parity/trash.$tt_fs.finder-delete-raw.txt"; then
      census_finder_restart   # a dialog was left up
    fi
    parity "trash.$tt_fs.trashes" census_trashes @MP@ "$tt_uid"
    census_record "trash.$tt_fs.trashes-dir" census_trashes_dir @MP@
    census_finder_trash >"$OUT/parity/trash.$tt_fs.finder-trash.txt" 2>&1
    tt_warn=$(bounded 300 "$AQUA" osascript -e 'tell application "Finder" to get warns before emptying of trash' 2>/dev/null </dev/null)
    bounded 1600 census_finder_ask trash-empty "$PARITY_CTL_MP" \
      'tell application "Finder"
set warns before emptying of trash to false
empty trash
end tell' >"$OUT/parity/trash.$tt_fs.empty-trash.txt" 2>&1
    echo "== status $?" >>"$OUT/parity/trash.$tt_fs.empty-trash.txt"
    grep -q '^osascript still waiting' "$OUT/parity/trash.$tt_fs.empty-trash.txt" && census_finder_restart
    case $tt_warn in true|false) census_osa "tell application \"Finder\" to set warns before emptying of trash to $tt_warn" ;; esac
    parity "trash.$tt_fs.after-empty" census_trashes @MP@ "$tt_uid"
    parity "tags.$tt_fs.set" census_tag_set @MP@
    parity "tags.$tt_fs.read" census_xattrs @MP@/tagged
    if census_remount_pair "$tt_h" "$tt_i"; then
      parity "tags.$tt_fs.after-remount" census_xattrs @MP@/tagged
      # spec: tests/parity-test.sh census_ttc_oversized_after_remount -- the oversized records after the read after the remount, so a dialog
      #   left up over Finder's copy never holds the volume from that eject. Up to 128 MiB written to a disk image (0.94 s on
      #   the dev box): 1 min a side, 2 for the step
      census_bound 600 census_record "tags.$tt_fs.oversized" census_xattr_big @MP@
      if census_big_src >/dev/null 2>&1; then census_bound 1600 census_record "tags.$tt_fs.oversized-finder" census_finder_copy @MP@
      else echo "# census_trash_tags_case $tt_fs: no big-src (its 256 KiB xattr could not be made), so no Finder copy of one"; fi
      # spec: tests/parity-test.sh census_ttc_big_copy -- Finder's copy-error dialog is the expected answer on a linuxfs volume: a waiting osascript means it is still up
      if cat "$OUT/parity/tags.$tt_fs.oversized-finder."*.txt 2>/dev/null | grep -q '^osascript still waiting'; then census_finder_restart; fi
    else
      notok "parity tags.$tt_fs.after-remount: no remount, so no tags read after one"
      tt_live=$(census_image_disk "$tt_i")
      if test -n "$tt_live" && { test "$tt_live" != "$PARITY_FS_DISK" || test "$(census_info "$PARITY_FS_MP" "Mount Point")" != "$PARITY_FS_MP"; }; then
        # spec: tests/parity-test.sh census_ttc_stale_said -- no live linuxfs mount to ask: a new attach that never mounted and could not be detached, or the old disk unmounted but not ejected
        echo "# census_trash_tags_case $tt_fs: $tt_live is attached but not mounted as the pair's volume, so no case step"; return 1
      elif test -n "$tt_live"; then   # its eject failed: it is still mounted; the control comes back
        census_attach "$tt_h" || { echo "# census_trash_tags_case $tt_fs: no HFS+ control again, so no case step"; return 1; }
        parity_pair "$CA_DISK" "$CA_MP" "$CA_VOL" "$tt_fs" "$PARITY_FS_DISK" "$PARITY_FS_MP" "$PARITY_FS_VOL"
      else
        census_pair_up "$tt_h" "$tt_i" "$tt_fs" || { echo "# census_trash_tags_case $tt_fs: cannot attach both again, so no case step"; return 1; }
      fi
    fi
  fi
  census_case "$tt_fs" hfs "case.$tt_fs.pathconf"
  census_case_bar "$tt_fs"
  tt_hd=$PARITY_CTL_DISK tt_hm=$PARITY_CTL_MP tt_hv=$PARITY_CTL_VOL
  if census_attach "$tt_x"; then
    parity_pair "$CA_DISK" "$CA_MP" "$CA_VOL" "$tt_fs" "$PARITY_FS_DISK" "$PARITY_FS_MP" "$PARITY_FS_VOL"
    census_case "$tt_fs" hfsx "case.$tt_fs.pathconf-hfsx"
    census_detach "$CA_DISK" apple
    parity_pair "$tt_hd" "$tt_hm" "$tt_hv" "$tt_fs" "$PARITY_FS_DISK" "$PARITY_FS_MP" "$PARITY_FS_VOL"
  else echo "# census_trash_tags_case $tt_fs: no HFSX control attached"; fi
  census_pair_down
}

# spec: tests/lib/parity.sh census_later -- Later: Time Machine (record-only, never checked)
# spec: tests/parity-test.sh census_later_no_isexcluded -- census_later: Later's Time Machine record: the HFS+ control beside the exFAT control, then beside ext4: Time Machine's
#   offer photographed 5 s after each attach (tm-offer), not awaited (it may never come for a linuxfs volume, and nothing
#   says System Events sees it on 10.9, where Finder's own eject alerts are invisible to it), and that said in shots.txt
#   (census_tm_shot). No destination is ever set: that would replace the guest's, and
#   backupd could remount a macFUSE volume (QEMU first). Without one, tmutil isexcluded says [Excluded] for every volume
#   (on CI: HFS+, exFAT and ext4 alike), so it is not asked; later.tm-excluded.txt says so.
census_tm_shot() {   # SIDE NAME
  census_pause 5; mkdir -p "$OUT/parity"
  echo "tm-offer $2: not awaited: the offer may never come for linuxfs, and System Events is not known to see it on 10.9; photographed after 5 s" >>"$OUT/parity/shots.txt"
  census_shot tm-offer "$1" nodismiss
}
census_later() {
  census_sysctl later
  echo "tmutil isexcluded: not asked: uninformative with no Time Machine destination, which the census never sets (every volume, HFS+ too, says [Excluded])" >"$OUT/parity/later.tm-excluded.txt"
  cl_c=$(parity_control hfs) && cl_cx=$(parity_control exfat) && cl_h=$(census_copy "$cl_c" later-hfs) &&
    cl_x=$(census_copy "$cl_cx" later-exfat) && cl_i=$(census_copy "$W/img/ext4.img" later-ext4) ||
    { echo "# census_later: no images"; return 1; }
  census_dismiss tm-offer-pre   # a kext alert left up would cover the offer, which comes after the attach
  census_attach "$cl_h" || { echo "# census_later: no HFS+ control attached"; return 1; }
  cl_hd=$CA_DISK cl_hm=$CA_MP cl_hv=$CA_VOL
  census_tm_shot hfs hfs
  for cl_k in exfat ext4; do
    if test "$cl_k" = exfat; then cl_img=$cl_x cl_side=apple; else cl_img=$cl_i cl_side=fs; fi
    census_dismiss tm-offer-pre
    census_attach "$cl_img" || { echo "# census_later: no $cl_k attached"; continue; }
    parity_pair "$cl_hd" "$cl_hm" "$cl_hv" "$cl_k" "$CA_DISK" "$CA_MP" "$CA_VOL"
    census_tm_shot fs "$cl_k"
    census_detach "$PARITY_FS_DISK" "$cl_side" "$PARITY_FS_MP"
  done
  census_detach "$cl_hd" apple
}

# spec: tests/lib/parity.sh parity_census_all -- all of it
# spec: tests/parity-test.sh census_worst_default -- census_worst_min CMD: the minutes census step CMD may take at its worst, with the console hung (every AppleScript, aqua
#   call and screenshot at its bound; disks attaching and ejecting as usual). Counted from each function's bounds:
#   Each function's own bounds: census_unicode 13 (two Finder steps of 60 s a side on ext4 and on FAT32, the pair window and its
#   shots); census_busy 23: the steps before census_busy_ejects (a stuck disk at each re-attach, about 9, TextEdit,
#   Finder's eject and seven quits), 17; census_busy_ejects' attempts, up to twice PARITY_BUSY_EJECTS (3) on each side, 12
#   at about 15 s, 3; each linuxfs busy eject (3 at most) 10 s more and census_lklfuse_gone's 30 s bound, 2;
#   census_holders' DiskArbitration and mount lines on those, 1: 17 + 3 + 2 + 1 = 23; census_spotlight 24 (two passes'
#   mdfind at 160 s a side, the refresh at 150 s a side, two Privacy panes); census_finder 24 (seven Get Info and window
#   views of about 113 s, two Desktop passes, three restarts); census_trash_tags_case 13 (Finder's delete and empty trash,
#   two restarts, the label, the xattr climb); census_later 5 (three dismissals and shots); an item 3 iteration 60: loop
#   1's bounds are attach -nomount 300 s, the UUID wait 60, the pause 6, diskutil unmount 600, ignore 600, diskutil mount
#   600, the mount wait 130, unignore 600, the fstab edit 30, the counted attach 600 and its mount wait 90 = 3616 s, 60
#   min, the (usually quick) detaches aside; loop 2's two attaches are about 25.
#   The steps between add, in seconds: census_after at each census_on step's end (and census_later's),
#   205: census_sweep 137 (hdiutil info 2, its 60 s budget, then the disk begun last, at its worst a linuxfs one still
#   mounted: mount 1, its unmount 2, census_lklfuse_gone 30, a failing census_detach 42 (two ejects of 10, two
#   census_holders of 10, the pause 2); one with no mount line is less: mount 1, ps 1, census_detach 42) and
#   census_finder_dialogs 68 (osascript 30, then one Finder restart at most, killall 30 and census_pause 6 bounded at 8:
#   the restart after an eject asked of Finder is that one); census_after after the stall, its sweep alone, 137; a
#   census_awaited window, pane or dialog wait, 17, in place of a pause 2 s longer than the 1 kept (census_finder_view,
#   names, privacy: 15 net) or of census_refresh's 3 (14 net) or census_finder_ask's 4 s (13 net); an eject's
#   census_finder_ask takes no wait but two shots, at 3 s and 15 s: at worst the pause and first shot
#   35, the second shot 30, for the 4 s and one shot of 30 before, 31 net; census_finder_ask's own
#   dismissal, 68; census_index_on's -E and second -i on, 60 a pass, and census_spotlight_diag, 10 a pass; tm-offer's
#   note, nothing. So:
#   census_unicode 13 + (2 names waits 30 + 205) / 60 = 16.9, 17;
#   census_busy 23 + (2 Finder ejects 2 x (68 + 31) = 198 + 205 + about 45 names-mode reads, 5) / 60 = 29.8, 31 (
#   one minute over, since 29.8 leaves too thin a margin under 30); the .fseventsd test after each side's cycles,
#   bounded at 10 s: 29.8 + 20 / 60 = 30.1, still 31;
#   The fs_usage capture adds to census_busy, in seconds: each side's fs_usage start, 1.5 (its pid, then half a second), and stop
#   at the cycles' end, 6 (census_fsu_stop's bounds, INT then TERM), 15; each side's census_custom_icon,
#   5, 10; the control's icon and one more unmount and mount, disks as usual, about 5; at each refusal, the whole lsof
#   table, 10, an fs_usage stop, 6, and its start again, 1.5: refusals were never counted at their bounds (each already
#   carries lsof's 90 s and the retry's 60), so at the rate CI saw, 2, 35; census_fsu_preflight, once a smoke, 21: 15 + 10 +
#   5 + 35 + 21 = 86, 30.1 + 86 / 60 = 31.5: 32. busy begins by 111; the end (143) does not move, so 164 of 180 stays. The smoke's finish runs census_fsu_abort every
#   time: with no pid file left, its pkill alone, 3 s at most, inside the copyback's 5 (9 s at most after a signal);
#   census_spotlight 24 + (2 refresh waits 28 + 2 panes 30 + 2 x 60 + 2 x 10 + 205) / 60 = 30.7, 31; then
#   census_index_mode's mdutil -s adds 30 a pass (bounded 300), and nothing that waits on the console (.fseventsd's own step,
#   a test -e); the ro pass's census_fsevents_wait, bounded at 7 s: 30.7 + (60 + 7) / 60 = 31.8, 32;
#   census_finder 24 + (7 views 105 + 205) / 60 = 29.2, 30; census_space adds six times (before and
#   after each side's Finder query, beside each side's Get Info), one sudo of df and du bounded at 5 s: 29.2 + 30 / 60 =
#   29.7, still 30;
#   census_trash_tags_case 13 + (3 census_finder_ask 3 x (68 + 13) = 243 + 205) / 60 = 20.5, 21;
#   census_da_root adds (bounded at 10 s) to each census_pair_up whose linuxfs attach mounts: spotlight's five
#   (each pass's pair and remount, and the ro pass's first pair, which makes the file), 31.8 + 50 / 60 = 32.6, 33;
#   census_finder's one, 29.7 + 10 / 60 = 29.9, 31 (29.8 was too thin a margin under 30 above); trash/tags/
#   case's two (its pair, then the remount's or the recovery's pair_up, never both), 20.5 + 20 / 60 = 20.8, 22 (as thin);
#   busy, unicode, later and the stall make no pair (census_attach alone) and do not move. census_lklfuse_gone's and
#   census_lklfuse_on's read of root's records (sudo and ps, 10 s each) is inside census_lklfuse_gone's 30 s bound, and
#   adds 20 s to census_sweep_disk's path with no mount line (64 s, under the 137 counted), and to census_detach_checked's
#   other callers: census_attach's not-mounted path and the stall's setup-failure detaches, each counted aside (the
#   stall's would fit its iteration's 63 regardless: 62.3 + 20 / 60 = 62.6); census_names_mode's sudo cat of _linuxfs's log
#   after each root attach (bounded at 10 s; about 45 a busy census, one a stall iteration) is a local read, counted as
#   typical within the names reads' 5 s, as they are, not at its bound;
#   The Trash's listing, the oversized xattr and its copy add to census_trash_tags_case, in seconds: census_finder_trash's osascript, 30; census_big_src's Python, 30 (once a
#   census, counted on each); Finder's copy of big-src on each side (census_finder_copy: census_finder_ask, 160 at its worst
#   under its census_bound, and the copy's reads), 2 x 160; and a Finder restart after them, 38: 418, 20.8 + 418
#   / 60 = 27.8, 28. trash/tags/case now begins by 115; census_finder's GPT image (census_unpack) at its 60 s bound: 29.9 + 1
#   = 30.9, still 31;
#   Stopping UnmountAssistantAgent adds to census_busy the killall of UnmountAssistantAgent after Finder's eject step, bounded at 10 s: 31.5 + 10 /
#   60 = 31.7, still 32, so 164 of 180 stays;
# spec: tests/lib/settle.sh settle -- settle before census_busy's counted unmounts and ejects adds, at 10 s each (its 8 s bound, counted in its
#   own 0.1 s ticks, which run over by up to a fifth: 9.6 s): the control's unmount after its icon, 1; (a)'s 20 cycles on each side, 40;
#   census_busy_ejects' counted ejects, 3 a side, 6: 47 x 10 = 470 s, 31.7 + 470 / 60 = 39.5, 40. That moves only when busy may begin (by 103
#   here, by 27 in census-a),
#   never the end (143; 67); typically
#   a settle is the volume's quiet second and its polls (two or three of about 0.5 s), about 1.5 s, so about 1.2 min a busy census;
#   census_later 5 + 205 / 60 = 8.4, 9;
#   a stall iteration 60 + 137 / 60 = 62.3, 63 (counted on each, though only the last is followed by the sweep);
#   anything else 11
census_worst_min() {
  case $1 in
  census_spotlight) echo 33 ;;
  census_busy) echo 40 ;;
  census_finder) echo 31 ;;
  census_trash_tags_case) echo 28 ;;
  census_unicode) echo 17 ;;
  census_later) echo 9 ;;
  stall | census_stall) echo 63 ;;
  *) echo 11 ;;
  esac
}
# spec: tests/parity-test.sh census_due_worst_skips -- census_due WHAT...: true while within PARITY_CENSUS_MIN minutes of CA_T0 (the smoke's start; with no CA_T0, always),
#   and while WHAT's first word, at its worst (census_worst_min), would end by PARITY_CENSUS_MIN + 11; else it says it
#   skips WHAT, and why, which it also leaves in CD_WHY. A census step is never cut short: the guest job's timeout would
#   lose every record, the smoke's too.
census_due() {
  CD_WHY=
  test -n "${CA_T0:-}" || return 0
  _cdu_e=$(($(date +%s) - CA_T0)) _cdu_w=$(census_worst_min "$1") _cdu_end=$((PARITY_CENSUS_MIN + 11))
  if test "$_cdu_e" -ge $((PARITY_CENSUS_MIN * 60)); then
    CD_WHY="out of time ($PARITY_CENSUS_MIN min)"
  elif test $((_cdu_e + _cdu_w * 60)) -gt $((_cdu_end * 60)); then
    CD_WHY="$1 may take $_cdu_w min, past the census's end ($_cdu_end min)"
  else return 0; fi
  echo "# census: $CD_WHY, skipped: $*"; return 1
}
# spec: tests/parity-test.sh census_on_unicode_time_notok -- census_on FS CMD...: CMD, when there is time and FS's image ($W/img/FS.img); NTFS with NTFSTakeover on, so linuxfs
#   mounts it rather than Apple's ntfs, and put back as it was after
# spec: tests/lib/parity.sh parity_census_all -- census_step_room IMAGE WHAT...: room on $W for one census step's copies (up to four 128 MiB control copies and two of
#   IMAGE: spotlight's two passes) over PARITY_START_FLOOR_KB, recorded in census-room.txt; short of it, the step is
#   skipped and that said
census_step_room() {
  _csr_k=$((4 * 131072 + 2 * $(census_kib "$1"))); shift
  census_room "$_csr_k" "$OUT/parity/census-room.txt" "$PARITY_START_FLOOR_KB" && return 0
  echo "# census: $CR_SAID, skipped: $*" | tee -a "$OUT/parity/census-room.txt"; return 1
}
census_on() {
  census_due "$2" "$1" || { census_not_run "$2" "$1" "$CD_WHY"; return 1; }
  test -f "$W/img/$1.img" || { echo "# census: no $W/img/$1.img, so no $2 $1"; census_not_run "$2" "$1" "no $1.img"; return 1; }
  census_step_room "$W/img/$1.img" "$2" "$1" || { census_not_run "$2" "$1" "no room on $W"; return 1; }
  _con_fs=$1; shift
  # spec: tools/fsrules.c fsrules_default_prefs -- both are on by default; the census sets them per filesystem anyway, so it
  #       reads NTFS through linuxfs and APFS read-only (its record says why: no .VolumeIcon.icns, the case step alone), whatever the prefs
  case $_con_fs in ntfs) _con_k=NTFSTakeover _con_v=true ;; apfs) _con_k=APFSWrite _con_v=false ;; *) _con_k= ;; esac
  if test -n "$_con_k"; then
    _con_old=$(bounded 300 defaults read dev.mavergreen.linuxfs "$_con_k" 2>/dev/null </dev/null)
    bounded 300 defaults write dev.mavergreen.linuxfs "$_con_k" -bool "$_con_v" >/dev/null 2>&1 </dev/null
  fi
  _con_b=$(census_attached)
  "$@"; _con_rc=$?
  census_after "after $1 $_con_fs" "$_con_b"
  if test -n "$_con_k"; then   # as it was
    case $_con_old in
    1) set -- write dev.mavergreen.linuxfs "$_con_k" -bool true ;;
    0) set -- write dev.mavergreen.linuxfs "$_con_k" -bool false ;;
    *) set -- delete dev.mavergreen.linuxfs "$_con_k" ;;
    esac
    bounded 300 defaults "$@" >/dev/null 2>&1 </dev/null
  fi
  census_clean
  return "$_con_rc"
}
# spec: tests/lib/parity.sh census_clean -- census_info_ok TEXT: TEXT is hdiutil info's own answer (its framework and driver lines head it)
census_info_ok() { printf '%s\n' "$1" | grep -q '^framework *:' && printf '%s\n' "$1" | grep -q '^driver *:'; }
# spec: tests/parity-test.sh census_clean_info_fails -- census_clean: the census's copies no longer attached removed (each is up to 320 MB, on the guest's own disk)
#   (nothing, when hdiutil info fails or does not answer as itself)
census_clean() {
  _ccl_i=$(bounded 600 hdiutil info 2>/dev/null </dev/null) && census_info_ok "$_ccl_i" || { echo "# census: hdiutil info failed, so no copy is removed"; return 1; }
  _ccl_att=$(printf '%s\n' "$_ccl_i" | awk '/^image-path/ { sub(/^image-path[ \t]*:[ \t]*/, ""); print }')
  for _ccl_f in "$W"/census/*.img; do
    test -f "$_ccl_f" || continue
    printf '%s\n' "$_ccl_att" | grep -qxF -- "$_ccl_f" || rm -f "$_ccl_f"
  done
}
# spec: tests/lib/parity.sh parity_census_all -- census_left_attached: every census or control image still attached, and census_unicode's two $W/img images ($PARITY_UNICODE_EXT4,
#   da-ext4-names) (a linuxfs disk whose eject failed is never detached by force), into $OUT/parity/census-left-attached.txt ("none" when none is) and said
# spec: tests/lib/parity.sh census_sweep -- census_attached: every census or control image attached, and census_unicode's two $W/img images, "DISK PATH" a line;
#   1 when hdiutil info fails or does not answer as itself
census_attached() {
  _cat_i=$(bounded 600 hdiutil info 2>/dev/null </dev/null) && census_info_ok "$_cat_i" || return 1
  printf '%s\n' "$_cat_i" | awk -v c="$W/census/" -v k="$W/ctl/" -v e="$W/img/$PARITY_UNICODE_EXT4.img" -v n="$W/img/da-ext4-names.img" '
    /^image-path/ { p = $0; sub(/^image-path[ \t]*:[ \t]*/, "", p); cur = (index(p, c) == 1 || index(p, k) == 1 || p == e || p == n); next }
    cur && /^\/dev\/disk[0-9]+[ \t]/ { print $1 " " p; cur = 0 }'
}
# spec: tests/parity-test.sh census_sweep_linuxfs -- on CI, 12 linuxfs disks were left attached (their
#   ejects failed busy once DiskArbitration untied them, item 4).
# spec: tests/parity-test.sh census_sweep_linuxfs -- census_sweep STEP BEFORE: every census disk attached now and not in BEFORE (census_attached's lines before STEP) is
#   freed, each begun only within PARITY_SWEEP_SECS (60) of the sweep's start: a linuxfs volume still mounted (census_fs_mp:
#   one of the six types from the disk or a slice, whatever DiskArbitration says) is unmounted by its mount point, its lklfuse waited for (30 s), then
#   the disk ejected (census_detach fs: never by force); a disk of Apple's mounted is ejected (census_detach apple). One
#   with nothing mounted that a live lklfuse may hold (one names /dev/rDISK, or the image is a linuxfs one, or ps
#   cannot say) is ejected, never detached by force (census_detach fs: a forced detach under a live lklfuse is a pulled
#   disk, QEMU first); only one of an image of Apple's (the controls and their copies), no lklfuse on it, is ejected or
#   detached (census_detach nomount). When mount cannot be read, nothing is tried on the disk. What became of each goes
#   to census-sweep.txt ("STEP: DISK PATH: ..."), what stays attached too.
PARITY_SWEEP_SECS=${PARITY_SWEEP_SECS:-60}
census_sweep() {
  mkdir -p "$OUT/parity"
  _csw_l=$(census_attached) || { echo "$1: hdiutil info failed, so nothing is swept" >>"$OUT/parity/census-sweep.txt"; return 1; }
  _csw_t0=$(date +%s) _csw_ifs=$IFS
  IFS='
'
  for _csw_x in $_csw_l; do
    IFS=$_csw_ifs
    test -n "$_csw_x" || continue
    printf '%s\n' "$2" | grep -qxF -- "$_csw_x" && continue
    if test $(($(date +%s) - _csw_t0)) -ge "$PARITY_SWEEP_SECS"; then
      echo "$1: $_csw_x: not tried: the sweep's $PARITY_SWEEP_SECS s are up"; continue
    fi
    echo "$1: $_csw_x: $(census_sweep_disk "${_csw_x%% *}" "${_csw_x#* }")"
  done >>"$OUT/parity/census-sweep.txt"
  IFS=$_csw_ifs
  return 0
}
# spec: tests/lib/parity.sh census_sweep_disk -- census_apple_image PATH: PATH is an image of Apple's filesystems: a control ($W/ctl/) or a copy of one (census_copy's
#   names: ctl-fat32, *-hfs, *-hfs-*, *-hfsx-*, *-exfat); anything else is taken as linuxfs
census_apple_image() {
  case $1 in "$W/ctl/"*) return 0 ;; esac
  case ${1##*/} in ctl-fat32.img | *-hfs.img | *-hfs-*.img | *-hfsx-*.img | *-exfat.img) return 0 ;; esac
  return 1
}
# spec: tests/parity-test.sh census_lklfuse_on_record -- census_lklfuse_on DISK: a live lklfuse's root record (census_root_live) names DISK's raw device as its source, or an
#   lklfuse's command does (/dev/rDISK, or a slice /dev/rDISKsN): 0 when one does, 1 when none does, 2 when ps cannot say
census_lklfuse_on() {
  census_root_live | awk -F'\t' -v r="/dev/r${1#/dev/}" '$2 == r || (index($2, r "s") == 1 && substr($2, length(r) + 2) ~ /^[0-9]+$/) { f = 1 } END { exit !f }' && return 0
  _clo_p=$(bounded 100 ps -axww -o command= 2>/dev/null </dev/null) || return 2
  test -n "$_clo_p" || return 2
  printf '%s\n' "$_clo_p" | awk -v r="/dev/r${1#/dev/}" '/lklfuse/ && !/awk/ { for (i = 1; i <= NF; i++) if ($i == r || index($i, r "s") == 1) f = 1 } END { exit !f }'
}
# spec: tests/lib/parity.sh census_sweep -- census_sweep_disk DISK PATH: census_sweep's work on one disk, attached from image PATH; says what became of it
census_sweep_disk() {
  _csd_n=${1#/dev/}
  _csd_ml=$(bounded 100 mount 2>/dev/null </dev/null) && printf '%s\n' "$_csd_ml" | grep -q ' on / (' ||
    { echo "mount unreadable; not tried"; return 1; }
  _csd_mp=$(printf '%s\n' "$_csd_ml" | census_fs_mp "$_csd_n" slices)
  if test -n "$_csd_mp"; then
    _csd_u=$(bounded 600 diskutil unmount "$_csd_mp" 2>&1 </dev/null) ||
      { echo "linuxfs at $_csd_mp: its unmount failed ($(printf '%s' "$_csd_u" | tr '\n' ' ')); left attached"; return 1; }
    bounded 300 census_lklfuse_gone "$_csd_mp" >/dev/null 2>&1 ||
      { echo "linuxfs at $_csd_mp: unmounted by its mount point, but an lklfuse still serves it 30 s on; left attached"; return 1; }
    if census_detach "$1" fs "$_csd_mp" >/dev/null 2>&1; then echo "linuxfs at $_csd_mp: unmounted by its mount point, then ejected"; return 0
    else echo "linuxfs at $_csd_mp: unmounted by its mount point; left attached"; return 1; fi
  fi
  # spec: tests/lib/parity.sh census_sweep -- no linuxfs mount line: is a live lklfuse on it, or may one be?
  if printf '%s\n' "$_csd_ml" | awk -v d="$_csd_n" 'index($0, "/dev/" d " on ") == 1 || index($0, "/dev/" d "s") == 1 { f = 1 } END { exit !f }'; then
    _csd_a="mounted by Apple's filesystems"
  else _csd_a="no mount line"; fi
  census_lklfuse_on "$1"; _csd_l=$?
  if test "$_csd_l" -eq 0; then _csd_w="an lklfuse names /dev/r$_csd_n"
  elif test "$_csd_l" -eq 2; then _csd_w="ps could not say whether an lklfuse holds it"
  elif ! census_apple_image "${2:-}"; then _csd_w="a linuxfs image"
  else _csd_w=; fi
  if test -n "$_csd_w"; then
    if census_detach "$1" fs >/dev/null 2>&1; then echo "$_csd_a, but $_csd_w: ejected"
    else echo "$_csd_a, but $_csd_w: its eject failed; left attached (never detached by force)"; return 1; fi
  elif test "$_csd_a" != "no mount line"; then
    if census_detach "$1" apple >/dev/null 2>&1; then echo ejected; else echo "left attached"; return 1; fi
  else
    if census_detach "$1" nomount >/dev/null 2>&1; then echo "nothing mounted, no lklfuse on it, an image of Apple's: detached"
    else echo "nothing mounted, no lklfuse on it, an image of Apple's; left attached"; return 1; fi
  fi
}
# spec: tests/lib/parity.sh parity_census_all -- census_after STEP BEFORE [nodialogs]: between census steps: census_sweep, then (unless nodialogs) census_finder_dialogs
census_after() {
  census_sweep "$1" "$2"
  test "${3:-}" = nodialogs || census_finder_dialogs "$1"
}
census_left_attached() {
  mkdir -p "$OUT/parity" || return 1
  _cla=$(census_attached) ||
    { echo "unknown: hdiutil info failed" >"$OUT/parity/census-left-attached.txt"; echo "# census: hdiutil info failed, so what is left attached is unknown"; return 1; }
  if test -z "$_cla"; then echo none >"$OUT/parity/census-left-attached.txt"; echo "# census: no census disk is left attached"; return 0; fi
  printf '%s\n' "$_cla" >"$OUT/parity/census-left-attached.txt"
  echo "# census: left attached (not detached by force): $(printf '%s\n' "$_cla" | tr '\n' ' ')"
}

# spec: tests/parity-test.sh census_part_a_order -- census_part_a: item 3 (PARITY_STALL_N; first, as the longest), item 1 on ext4, btrfs, xfs, f2fs and NTFS,
#   item 4 on ext4 and xfs, item 5 on ext4
census_part_a() {
  if census_due census_stall && census_step_room "$W/img/ext4.img" census_stall; then
    ca_b=$(census_attached); census_stall; census_after census_stall "$ca_b" nodialogs; census_clean
  fi
  for ca_fs in ext4 btrfs xfs f2fs ntfs; do census_on "$ca_fs" census_unicode "$ca_fs"; done
  for ca_fs in ext4 xfs; do census_on "$ca_fs" census_busy "$ca_fs"; done
  census_on ext4 census_spotlight ext4
}
# spec: tests/parity-test.sh census_part_b_order -- census_part_b: item 6 and item 7 on ext4, btrfs, xfs, f2fs, NTFS and APFS (item 7's case step alone on
#   APFS), then Later
census_part_b() {
  for ca_fs in ext4 btrfs xfs f2fs ntfs apfs; do census_on "$ca_fs" census_finder "$ca_fs"; done
  for ca_fs in ext4 btrfs xfs f2fs ntfs apfs; do census_on "$ca_fs" census_trash_tags_case "$ca_fs"; done
  if census_due census_later && census_step_room "$W/img/ext4.img" census_later; then
    ca_b=$(census_attached); census_later; census_after census_later "$ca_b"; census_clean
  fi
}
# spec: tests/parity-test.sh census_part_a_order -- parity_census_part all|a|b: the census, or a part of it (any other is not ok, status 2): the controls the part
#   uses made (a: HFS+, HFSX and FAT32; b: HFS+, HFSX and exFAT; all: the four), then its steps (all: a's then b's), then census_names_bar,
#   census_refusals_bar and census_left_attached over what it ran. Nothing is begun past its minutes (all PARITY_CENSUS_MIN, 132; a
#   PARITY_CENSUS_MIN_A; b PARITY_CENSUS_MIN_B) from the smoke's start (PARITY_T0; the census's own start without it). Nothing runs when $W
#   lacks room for its controls and PARITY_START_FLOOR_KB; a step without room for its own copies is skipped, and the next tried
#   (census-room.txt says which).
parity_census_part() {
  case $1 in
  all) ca_ctl="hfs hfsx fat32 exfat" ca_n=4 ;;
  a) ca_ctl="hfs hfsx fat32" ca_n=3 PARITY_CENSUS_MIN=$PARITY_CENSUS_MIN_A ;;
  b) ca_ctl="hfs hfsx exfat" ca_n=3 PARITY_CENSUS_MIN=$PARITY_CENSUS_MIN_B ;;
  *) notok "census part '$1': not all, a or b"; return 2 ;;
  esac
  : "${PARITY_STALL_N:=50}"
  CA_T0=${PARITY_T0:-$(date +%s)} CA_LOG0=$(census_log_pos)
  # spec: tests/parity-test.sh census_sweep_after_stall -- room for the part's 128 MiB controls (each step checks its own copies: census_step_room)
  if ! census_room $((ca_n * 131072)) "$OUT/parity/census-room.txt" "$PARITY_START_FLOOR_KB"; then
    echo "# census: $CR_SAID: no census" | tee -a "$OUT/parity/census-room.txt"
    # spec: tests/parity-test.sh census_part_b_room_notok -- a census with no room fails: item 1's not ok on each filesystem (all, a); part b, which has no
    #   item 1, its own not ok, or its guest would pass having checked nothing
    case $1 in
    all | a) for ca_fs in ext4 btrfs xfs f2fs ntfs; do census_not_run census_unicode "$ca_fs" "no room on $W for the census"; done ;;
    b) notok "census part b: no room on $W for its controls ($CR_SAID)" ;;
    esac
    census_left_attached; return 1
  fi
  for ca_k in $ca_ctl; do parity_control "$ca_k" >/dev/null || echo "# census: cannot make the $ca_k control"; done
  : >"$OUT/parity/names-mode.txt"
  case $1 in all | a) census_part_a ;; esac
  case $1 in all | b) census_part_b ;; esac
  census_names_bar
  census_refusals_bar "${CA_LOG0:-0}"
  census_left_attached
}
# spec: tests/parity-test.sh census_all_order -- parity_census_all: the census, record-only: the four controls made, then item 3 (PARITY_STALL_N, 50 unless set; first,
#   as the longest), items 1 and 7 on ext4, btrfs, xfs, f2fs and NTFS, item 4 on ext4 and xfs, item 5 on ext4, item 6 on
#   those and APFS, item 7's case step on APFS too, then Later. Nothing is begun past PARITY_CENSUS_MIN (132) minutes
#   from the smoke's start: parity_census_part all
parity_census_all() { parity_census_part all; }
