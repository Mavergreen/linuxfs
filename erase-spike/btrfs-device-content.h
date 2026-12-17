#ifndef BTRFS_DEVICE_CONTENT_H
#define BTRFS_DEVICE_CONTENT_H
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#define SCOUT_SECTOR 512u

/* Read-only. NULL final sector means the entire extent must be zero.
 * Returns 1 on exact match, 0 on content mismatch, -1 on invalid or unreadable input. */
int scout_match_content(uint64_t length, const unsigned char *last_sector,
                       ssize_t (*read_at)(void *, void *, size_t, off_t), void *context);
#endif
