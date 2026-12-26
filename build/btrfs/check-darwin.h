/* spec: build/btrfs/check.sh -- included first in btrfs-progs' disk-io.c, volumes.c and extent_io.c: their opens go to
 * media_darwin_checker_file, a pread that fails ends the run with 8 however it goes on, and disk-io.c sizes a device with btrfs_check_darwin_size (check-narrow.py) */
#ifndef LINUXFS_BTRFS_CHECK_DARWIN_H
#define LINUXFS_BTRFS_CHECK_DARWIN_H

#include <fcntl.h>
#include <sys/types.h>
#include <unistd.h>

int btrfs_check_darwin_open(const char *path, int flags, ...);
off_t btrfs_check_darwin_size(int fd);
ssize_t btrfs_check_darwin_pread(int fd, void *buf, size_t len, off_t off);

#define open(...) btrfs_check_darwin_open(__VA_ARGS__)
#define pread btrfs_check_darwin_pread

#endif
