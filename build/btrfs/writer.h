#ifndef LINUXFS_BTRFS_WRITER_H
#define LINUXFS_BTRFS_WRITER_H
#include "format.h"

/* IO addresses are relative to a single held slice. check returns true
 * only while that same admitted descriptor and extent remain valid. */
struct slice_io {
    void *context;
    uint64_t length;
    int (*check)(void *);
    ssize_t (*read)(void *, void *, size_t, off_t);
    ssize_t (*write)(void *, const void *, size_t, off_t);
    int (*flush)(void *);
};
int btrfs_single_source(const struct slice_io *io);
int btrfs_erase(const struct slice_io *io, const char *label);
#endif
