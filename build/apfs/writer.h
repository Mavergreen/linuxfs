#ifndef LINUXFS_APFS_WRITER_H
#define LINUXFS_APFS_WRITER_H
#include "apfs.h"

/* IO addresses are relative to a single held slice. check returns true
 * only while that same admitted descriptor and extent remain valid.
 * block_size is the device logical/physical alignment (512..4096, power of 2). */
struct slice_io {
    void *context;
    uint64_t length;
    uint32_t block_size;
    int (*check)(void *);
    ssize_t (*read)(void *, void *, size_t, off_t);
    ssize_t (*write)(void *, const void *, size_t, off_t);
    int (*flush)(void *);
};
int apfs_erase(const struct slice_io *io, const char *label);
#endif
