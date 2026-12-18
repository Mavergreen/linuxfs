#ifndef LINUXFS_BTRFS_FORMAT_H
#define LINUXFS_BTRFS_FORMAT_H
#include <stdint.h>
#include <sys/types.h>

/* Generate one fresh filesystem against a logical zero image. No device I/O.
 * A successful build makes its ordered writes and flushes available once.
 * A NULL data pointer represents a required flush. */
typedef int (*btrfs_output)(void *, off_t, const void *, size_t);
int btrfs_build(uint64_t bytes, const char *label);
int btrfs_expected(off_t offset, void *buffer, size_t length);
int btrfs_emit(btrfs_output output, void *context);
#endif
