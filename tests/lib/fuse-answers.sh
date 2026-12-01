# platform: host-agnostic -- Linux (GNU stat); sourced by tests/apfs-fixtures-linux.sh, tests/lklfuse-gone-linux.sh
#   and tests/apfs-fixtures-race-linux.sh.
#   fuse_answers DIR PID [SECONDS]
#                          0 when the FUSE daemon PID still runs and has answered a statfs of DIR, its mount point;
#                          the look is bounded at SECONDS (default 10). lklfuse puts up its FUSE mount before LKL
#                          mounts the disk, and a refused mount comes down while lklfuse lives on, leaving the bare
#                          directory: so this is one look, not a look at /proc/mounts and then another at DIR, which
#                          can straddle that unmount and see the bare directory as the mount. statfs on DIR says
#                          FUSE's magic (0x65735546) only when the daemon answered it; it fails on a mount whose
#                          daemon gave up, and says the directory's own filesystem once the mount is gone.
#   fuse_up DIR PID        fuse_answers, again every 0.1 s, until it holds (0) or PID is gone or FUSE_UP_SECONDS
#                          (default 20: the 200 tries of 0.1 s these tests waited before) have passed in all (1).
# platform: the magic would also come from a DIR whose parent filesystem is itself FUSE, and the kernel answers
#           statfs itself, without the daemon, for a caller the mount does not allow (not its owner, no
#           allow_other); these tests make DIR under /tmp, as the user who mounts it, so neither applies
fuse_answers() {
  test "$(timeout "${3:-10}" stat -f -c %t "$1" 2>/dev/null)" = 65735546 && kill -0 "$2" 2>/dev/null
}
fuse_up() {
  _fu_end=$(($(date +%s) + ${FUSE_UP_SECONDS:-20}))
  while _fu_left=$((_fu_end - $(date +%s))); test "$_fu_left" -gt 0 && kill -0 "$2" 2>/dev/null; do
    fuse_answers "$1" "$2" "$_fu_left" && return 0
    sleep 0.1
  done
  return 1
}
