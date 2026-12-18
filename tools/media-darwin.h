#ifndef LINUXFS_MEDIA_DARWIN_H
#define LINUXFS_MEDIA_DARWIN_H

#include "media.h"
#include <sys/types.h>

/* A mount snapshot of supported direct media on Mavericks, not a lock. FD
 * must stay open; PATH must be its canonical devfs node, raw or block. */
enum media_overlap media_darwin_mount_overlap(int fd, const char *path);

/* Independent layout test against live IOKit siblings of a direct GPT leaf.
 * Not an on-disk GPT validator or a mount decision. */
enum media_overlap media_darwin_slice_layout(int fd, const char *path);

/* Writer admission. On success the
 * returned fd owns the kernel lock; the caller must never reopen by name. */
int media_darwin_open_formatter(const char *path);

/* Immutable identity of a held raw 512-byte AHCI/GPT slice. */
struct media_binding {
    struct media_extent range;
    uint64_t id, whole, scheme;
    dev_t device;
};
int media_darwin_bind(int fd, const char *path, struct media_binding *binding);
int media_darwin_recheck(int fd, const char *path, const struct media_binding *binding);

/* Formatter-only open seam. Legacy regular-file targets remain separate
 * from device authorization; truncation is deferred until fstat. */
int media_darwin_formatter_file(const char *path, int flags, mode_t mode);

#endif
