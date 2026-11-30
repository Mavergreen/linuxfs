# platform: host-agnostic -- Linux (GNU stat); sourced by tests/apfs-fixtures-linux.sh, tests/lklfuse-gone-linux.sh
#   and tests/apfs-fixtures-race-linux.sh.
#   fuse_answers DIR PID   0 when the FUSE daemon PID still runs and has answered a statfs of DIR, its mount point.
#                          lklfuse puts up its FUSE mount before LKL mounts the disk, and a refused mount comes down
#                          while lklfuse lives on, leaving the bare directory: so this is one look, not a look at
#                          /proc/mounts and then another at DIR, which can straddle that unmount and see the bare
#                          directory as the mount. statfs on DIR says FUSE's magic (0x65735546) only when the
#                          daemon answered it; it fails on a mount whose daemon gave up, and says the directory's
#                          own filesystem once the mount is gone. The look is bounded at 10 s.
fuse_answers() {
  test "$(timeout 10 stat -f -c %t "$1" 2>/dev/null)" = 65735546 && kill -0 "$2" 2>/dev/null
}
