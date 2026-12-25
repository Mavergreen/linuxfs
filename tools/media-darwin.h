#ifndef LINUXFS_MEDIA_DARWIN_H
#define LINUXFS_MEDIA_DARWIN_H

#include "media.h"
#include <sys/types.h>

/* A mount snapshot of direct and CoreStorage/AppleRAID-backed media on
 * Mavericks, not a lock. FD must stay open; PATH must be its canonical devfs
 * node, raw or block. */
enum media_overlap media_darwin_mount_overlap(int fd, const char *path);

/* Independent layout test against live IOKit siblings of a supported leaf
 * (GPT, MBR, APM, or partitionless whole disk). Not an on-disk validator or
 * a mount decision. */
enum media_overlap media_darwin_slice_layout(int fd, const char *path);

/* Writer admission. On success the returned fd owns the kernel lock; the
 * caller must never reopen by name. Emits one-line refusal reasons to stderr. */
int media_darwin_open_formatter(const char *path);

/* Immutable identity of a held leaf IOMedia (slice or partitionless whole disk). */
struct media_binding {
    struct media_extent range;
    uint64_t id, whole, scheme;
    dev_t device;
    uint32_t logical_block, physical_block;
    int is_gpt;
};
int media_darwin_bind(int fd, const char *path, struct media_binding *binding);
int media_darwin_recheck(int fd, const char *path, const struct media_binding *binding);

/* Formatter-only open seam. Legacy regular-file targets remain separate
 * from device authorization; truncation is deferred until fstat. */
int media_darwin_formatter_file(const char *path, int flags, mode_t mode);

/* Checker-only open seam (the checkers fsck_macfuse_<fs> runs). A disk opens
 * read-only, or read-write under an exclusive lock, only when it resolves, is
 * not the startup volume, and nothing mounts it or its backing extent; it is
 * never wiped. Regular files open as asked. Refusals: one line on stderr. */
int media_darwin_checker_file(const char *path, int flags, mode_t mode);

#endif
