#ifndef LINUXFS_APFS_WRITER_H
#define LINUXFS_APFS_WRITER_H
#include "apfs.h"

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
enum { APFS_NOT_BLANK = 2 };
int apfs_erase(const struct slice_io *io, const char *label);
#endif
