/* spec: build/btrfs/check.sh -- included first in btrfs-progs' disk-io.c and volumes.c: their opens go to media_darwin_checker_file */
#ifndef LINUXFS_BTRFS_CHECK_DARWIN_H
#define LINUXFS_BTRFS_CHECK_DARWIN_H

#include <fcntl.h>

int btrfs_check_darwin_open(const char *path, int flags, ...);

#define open(...) btrfs_check_darwin_open(__VA_ARGS__)

#endif
