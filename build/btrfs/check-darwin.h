/* spec: build/btrfs/check.sh -- included first in btrfs-progs' disk-io.c and volumes.c: their opens go to media_darwin_checker_file,
 * and disk-io.c sizes a device with btrfs_check_darwin_size (check-narrow.py) */
#ifndef LINUXFS_BTRFS_CHECK_DARWIN_H
#define LINUXFS_BTRFS_CHECK_DARWIN_H

#include <fcntl.h>

#include <sys/types.h>

int btrfs_check_darwin_open(const char *path, int flags, ...);
off_t btrfs_check_darwin_size(int fd);

#define open(...) btrfs_check_darwin_open(__VA_ARGS__)

#endif
