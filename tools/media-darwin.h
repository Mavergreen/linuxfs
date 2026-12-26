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

/* fsync, then the disk's own cache flush (DKIOCSYNCHRONIZECACHE): 0, or -1 with errno. ENOTTY, ENOTSUP and EOPNOTSUPP to the
 * second are a disk that lacks the command, which is no failure; of a regular file only ENOTTY is. */
int media_darwin_flush(int fd);

/* Checker-only open seam (the checkers fsck_macfuse_<fs> runs). It opens one
 * path only, the one MEDIA_CHECKER_DEVICE names in the environment: never a
 * path a volume names. A disk opens read-only, or read-write under an exclusive
 * lock, only under the formatter's admission (not the startup volume, a leaf,
 * a disjoint layout, a usable GPT slice, nothing mounted), every open must be
 * the same instance, and it is never wiped. A regular file opens only when the
 * process is not root (tests). Refusals: one line on stderr. */
#define MEDIA_CHECKER_DEVICE "LINUXFS_CHECKER_DEVICE"
int media_darwin_checker_file(const char *path, int flags, mode_t mode);

#endif
