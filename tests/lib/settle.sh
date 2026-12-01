# platform: host-agnostic
#   Sourced by tests/smoke-mavericks.sh (and tests/parity-test.sh), which provide notok and W. tests/lib/parity.sh calls settle as the
#   smoke's.
#   settle MP            waits until no process but Spotlight's mds has had a file open on MP (or under it) for a whole second, as
#                        root's lsof sees it (sudo -n lsof: the user's own lsof cannot see root's processes), polling every 0.1 s,
#                        8 s at most from its call. Returns 0 at once when nothing is mounted on MP. Returns 0 either way, never
#                        retrying anything: the unmount after it, run once as before, decides. When the 8 s run out it says who
#                        last held MP ("# settle: MP still held by COMMAND (pid PID), ... after 8 s; the unmount goes ahead"); when
#                        sudo -n or lsof fails, or does not answer within 4 s, it says so at once ("# settle: cannot see who holds MP
#                        (ERROR); the unmount goes ahead"). Either is also kept for settle_flush. Each poll says how long lsof took
#                        and what it saw ("# settle: MP: lsof 0.4 s, quiet" or "..., held by ..."), on settle's output alone
#   settle_parse MP      filter: lsof -F pcn's table in, who has a file open on MP or under it out, mds left out: "COMMAND (pid PID)"
#                        joined by ", " (nothing when no one)
#   settle_flush         says what settle kept since the last flush, and forgets it: a timeout as its # line, a failure as
#                        a not ok (notok). The smoke's ok and notok call it first, so a settle's note shows in the TAP
#                        output beside the check that follows it, wherever settle's own output went. The notes are kept in
#                        SETTLE_NOTES (default W/settle-notes.txt)
# spec: tests/parity-test.sh settle_clears -- a volume just mounted is read at once: Finder lists its root and IconServicesAgent
#   reads its 1 MB /.VolumeIcon.icns (4 KiB FUSE reads, about 115 ms on linuxfs), and an unmount inside either span is
#   refused busy; the hold ends about 10 ms after the app closes its file. HFS+ answers in a few ms, so its span is tiny.
#   A test's unmount that is to succeed waits for those holders first, on linuxfs and the HFS+ control alike.
# platform: Spotlight's mds holds the root of every volume open, HFS+'s too, and never blocks its unmount: it is no holder
#   to wait for
# spec: tests/parity-test.sh settle_quiet_second -- one empty poll proves nothing: Finder and IconServicesAgent may not have opened the
#   volume yet. In the busy experiment no unmount was refused 1 s or more after its mount, so a volume quiet for a whole
#   second is taken as settled: two empty polls begun a second or more apart, every poll between them empty (one slow poll is
#   one snapshot, not a second: settle_quiet_spans), and a holder seen within that second starts it over (settle_quiet_restarts)
# spec: tests/parity-test.sh settle_bound -- 8 s from the call: room for a second of quiet after holds of up to 7 s, against
#   the longest hold seen (the icon read, about 115 ms) and the 1.7-2.2 s DiskArbitration took to report such a refusal, and
#   for two polls of lsof at its slowest (4 s each); short enough that a holder that never lets go costs little. That 8 s is
#   settle's worst in its own ticks; tests/lib/parity.sh census_worst_min counts 10 (each tick's sleep and test run over
#   0.1 s, by up to a fifth, as the 5 s bound's 6 allowed); a quiet volume's, about 1.5 s (its second, and the poll begun after it)
# spec: tests/parity-test.sh settle_bound_kept -- the bound holds whatever lsof does. Root's sudo cannot be signalled by the user, and a
#   command substitution waits for every holder of its pipe to let go, so settle never reads lsof through a pipe: each poll runs in the
#   background, its output, errors and status in files, and settle counts its own ticks (0.1 s sleeps) while it waits, giving up on a
#   poll after 4 s. lsof is asked for MP's filesystem alone (+f -- MP), with -b: it takes MP's device from the mount table and
#   stats nothing, which a stalled lklfuse would block until macFUSE's daemon timeout; settle_parse matches the names
# platform: lsof's time on the CI guest: listing the whole table (CI run 46525657791) took a second or more a poll (101 polls in
#   94 settles, the cycles 3 s apart) and once, in about 154 polls across census-a and the smoke, more than 2 s; asked for one
#   mount point's files (+f -- MP) it still scans every process, and the busy experiment's round 3 measured 0.2-0.8 s. 4 s a
#   poll keeps about twice the worst seen; the per-poll lines say what CI sees, to confirm it
settle_parse() {
  awk -v m="$1" '/^p/ { p = substr($0, 2); c = ""; next } /^c/ { c = substr($0, 2); next }
    /^n/ { n = substr($0, 2); if (c != "mds" && !(p in seen) && (n == m || index(n, m "/") == 1)) { seen[p] = 1; printf "%s%s (pid %s)", s, c, p; s = ", " } }
    END { if (s != "") print "" }'
}
settle_notes_file() { echo "${SETTLE_NOTES:-$W/settle-notes.txt}"; }
settle() {
  # platform: mount lists the table getfsstat keeps (MNT_NOWAIT), asking no filesystem, so it answers even over a stalled lklfuse
  mount | grep -qF " on $1 (" || return 0
  _st_e= _st_r= _st_h= _st_q= _st_t=0 _st_k=0
  if ! _st_d=$(mktemp -d "${TMPDIR:-/tmp}/settle.XXXXXX"); then _st_e="mktemp -d failed"; _st_r=error; fi
  while test -z "$_st_r"; do
    _st_k=$((_st_k + 1)) _st_s=$_st_t _st_f=$_st_d/$_st_k
    (sudo -n lsof -b -w -n -P +c 0 -F pcn +f -- "$1" >"$_st_f.out" 2>"$_st_f.err"; echo "$?" >"$_st_f.rc") </dev/null >/dev/null 2>&1 &
    while ! test -s "$_st_f.rc"; do
      if test $((_st_t - _st_s)) -ge 40; then _st_e="sudo -n lsof -b -w -n -P +c 0 -F pcn +f -- $1 did not answer within 4 s"; _st_r=error; break; fi
      if test "$_st_t" -ge 80; then _st_r=timeout; break; fi
      sleep 0.1; _st_t=$((_st_t + 1))
    done
    test -z "$_st_r" || break
    _st_c=$(cat "$_st_f.rc")
    _st_e=$(grep -hE '^(sudo|lsof):' "$_st_f.err" "$_st_f.out" | head -n 1)
    if test -n "$_st_e" || test "$_st_c" -gt 1; then _st_e=${_st_e:-"sudo -n lsof: status $_st_c"}; _st_r=error; break; fi
    _st_h=$(settle_parse "$1" <"$_st_f.out")
    echo "# settle: $1: lsof $(((_st_t - _st_s) / 10)).$(((_st_t - _st_s) % 10)) s, ${_st_h:+held by }${_st_h:-quiet}"
    if test -n "$_st_h"; then _st_q=
    else
      : "${_st_q:=$_st_s}"
      if test $((_st_s - _st_q)) -ge 10; then _st_r=settled; break; fi
    fi
    if test "$_st_t" -ge 80; then _st_r=timeout; break; fi
    sleep 0.1; _st_t=$((_st_t + 1))
  done
  test -z "${_st_d:-}" || rm -rf "$_st_d"
  case $_st_r in
  settled) return 0 ;;
  error)
    echo "# settle: cannot see who holds $1 ($_st_e); the unmount goes ahead"
    echo "not ok: settle: cannot see who holds $1 ($_st_e)" >>"$(settle_notes_file)" ;;
  *)
    _st_l="# settle: $1 still held by ${_st_h:-no one by now} after 8 s; the unmount goes ahead"
    echo "$_st_l"; echo "$_st_l" >>"$(settle_notes_file)" ;;
  esac
  return 0
}
settle_flush() {
  _sf_f=$(settle_notes_file)
  test -s "$_sf_f" || return 0
  _sf_l=$(cat "$_sf_f"); rm -f "$_sf_f"
  _sf_ifs=$IFS; IFS='
'; set -f
  for _sf_x in $_sf_l; do
    IFS=$_sf_ifs; set +f
    case $_sf_x in "not ok: "*) notok "${_sf_x#not ok: }" ;; *) echo "$_sf_x" ;; esac
    IFS='
'; set -f
  done
  IFS=$_sf_ifs; set +f
}
