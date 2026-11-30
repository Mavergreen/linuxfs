# platform: host-agnostic
#   Sourced by tests/smoke-mavericks.sh (and tests/parity-test.sh), which provide bounded (tenths of a second; 124 and a
#   "hung:" line on a timeout), notok and W. tests/lib/parity.sh calls settle as the smoke's.
#   settle MP            waits until no process but Spotlight's mds has had a file open on MP for a whole second, as root's
#                        lsof sees it (sudo -n lsof: the user's own lsof cannot see root's processes), polling every 0.1 s,
#                        5 s at most from its call. Returns 0 either way, never retrying anything: the unmount after it,
#                        run once as before, decides. When the 5 s run out it says who still holds MP ("# settle: MP still
#                        held by COMMAND (pid PID), ... after 5 s; the unmount goes ahead"); when sudo -n or lsof fails it
#                        says so at once ("# settle: cannot see who holds MP (ERROR); the unmount goes ahead"). Either is
#                        also kept for settle_flush
#   settle_holders MP    who has a file open on MP, mds left out: "COMMAND (pid PID)" joined by ", " (nothing when no one);
#                        status 2 and the error when sudo -n or lsof failed or hung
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
#   second is taken as settled, and a holder seen within that second starts it over (settle_quiet_restarts)
# spec: tests/parity-test.sh settle_bound -- 5 s from the call: room for a second of quiet after holds of up to 4 s, against
#   the longest hold seen (the icon read, about 115 ms) and the 1.7-2.2 s DiskArbitration took to report such a refusal; short
#   enough that a holder that never lets go costs little. A settle's worst is that 5 s and the closing lsof's 2 s: 7 s
#   (tests/lib/parity.sh census_worst_min counts it); a quiet volume's, about a second
settle_holders() {
  _sh_o=$(bounded 20 sudo -n lsof -w +c 0 -F pc "$1" 2>&1 </dev/null); _sh_rc=$?
  # platform: lsof's status is 1 when nothing has a file open on MP, as well as on some errors, so its words decide
  _sh_e=$(printf '%s\n' "$_sh_o" | grep -E '^(sudo|lsof|hung):' | head -n 1)
  if test -n "$_sh_e" || test "$_sh_rc" -gt 1; then echo "${_sh_e:-sudo -n lsof: status $_sh_rc}"; return 2; fi
  printf '%s\n' "$_sh_o" | awk '/^p/ { p = substr($0, 2) } /^c/ { c = substr($0, 2); if (c != "mds") { printf "%s%s (pid %s)", s, c, p; s = ", " } } END { if (s != "") print "" }'
}
# spec: tests/parity-test.sh settle_quiet_restarts -- settle_wait MP: the polls (50 at most, so a stand-in sleep that does not sleep still
#   ends). A background sleep 1 times the quiet second: begun at the first empty poll, stopped by a holder, and settled when
#   it has ended with every poll since empty. 0 settled; 1 still held after the last poll; 2 and the error when a poll failed
settle_wait() {
  _sw_i=0 _sw_q=
  while :; do
    _sw_h=$(settle_holders "$1") || { test -z "$_sw_q" || kill "$_sw_q" 2>/dev/null; echo "$_sw_h"; return 2; }
    if test -n "$_sw_h"; then
      test -z "$_sw_q" || kill "$_sw_q" 2>/dev/null; _sw_q=
    elif test -z "$_sw_q"; then
      sleep 1 & _sw_q=$!
    elif ! kill -0 "$_sw_q" 2>/dev/null; then
      return 0
    fi
    _sw_i=$((_sw_i + 1))
    test "$_sw_i" -lt 50 || { test -z "$_sw_q" || kill "$_sw_q" 2>/dev/null; return 1; }
    sleep 0.1
  done
}
settle_notes_file() { echo "${SETTLE_NOTES:-$W/settle-notes.txt}"; }
settle() {
  _st_o=$(bounded 50 settle_wait "$1" 2>&1); _st_rc=$?
  case $_st_rc in
  0) return 0 ;;
  2) _st_l="# settle: cannot see who holds $1 ($(printf '%s\n' "$_st_o" | tail -n 1)); the unmount goes ahead"
    echo "$_st_l"; echo "not ok: settle: cannot see who holds $1 ($(printf '%s\n' "$_st_o" | tail -n 1))" >>"$(settle_notes_file)" ;;
  *) _st_h=$(settle_holders "$1") || _st_h="no one lsof could see ($_st_h)"
    _st_l="# settle: $1 still held by ${_st_h:-no one by now} after 5 s; the unmount goes ahead"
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
