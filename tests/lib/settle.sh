# platform: host-agnostic
#   Sourced by tests/smoke-mavericks.sh (and tests/parity-test.sh), which provide bounded (tenths of a second; 124 and a
#   "hung:" line on a timeout). tests/lib/parity.sh calls settle as the smoke's.
#   settle MP            waits, at most 5 s, until no process but Spotlight's mds has a file open on MP, as root's lsof
#                        sees it (sudo -n lsof: the user's own lsof cannot see root's processes), polling every 0.1 s.
#                        Returns 0 either way, never retrying anything: when the bound runs out it says who still holds
#                        MP ("# settle: MP still held by COMMAND (pid PID), ... after 5 s; the unmount goes ahead") and
#                        the unmount after it, run once as before, decides.
#   settle_holders MP    who has a file open on MP, mds left out: "COMMAND (pid PID)" joined by ", " (nothing when no one)
# spec: tests/parity-test.sh settle_clears -- a volume just mounted is read at once: Finder lists its root and IconServicesAgent
#   reads its 1 MB /.VolumeIcon.icns (4 KiB FUSE reads, about 115 ms on linuxfs), and an unmount inside either span is
#   refused busy; the hold ends about 10 ms after the app closes its file. HFS+ answers in a few ms, so its span is tiny.
#   A test's unmount that is to succeed waits for those holders first, on linuxfs and the HFS+ control alike.
# platform: Spotlight's mds holds the root of every volume open, HFS+'s too, and never blocks its unmount: it is no holder
#   to wait for
# spec: tests/parity-test.sh settle_bound -- 5 s: forty times the longest hold seen (the icon read, about 115 ms), and twice
#   the 1.7-2.2 s DiskArbitration took to report such a refusal; short enough that a holder that never lets go costs
#   little. A settle's worst is that 5 s and the closing lsof's 2 s: 7 s (tests/lib/parity.sh census_worst_min counts it)
settle_holders() {
  bounded 20 sudo -n lsof +c 0 -F pc "$1" 2>/dev/null </dev/null |
    awk '/^p/ { p = substr($0, 2) } /^c/ { c = substr($0, 2); if (c != "mds") { printf "%s%s (pid %s)", s, c, p; s = ", " } } END { if (s != "") print "" }'
}
# spec: tests/parity-test.sh settle_bound -- settle_wait MP: the polls, 50 at most (a stand-in sleep that does not sleep still ends);
#   1 when MP is still held after the last
settle_wait() {
  _sw_i=0
  while test -n "$(settle_holders "$1")"; do
    _sw_i=$((_sw_i + 1))
    test "$_sw_i" -lt 50 || return 1
    sleep 0.1
  done
}
settle() {
  bounded 50 settle_wait "$1" >/dev/null 2>&1 && return 0
  _st_h=$(settle_holders "$1")
  echo "# settle: $1 still held by ${_st_h:-no one by now} after 5 s; the unmount goes ahead"
  return 0
}
