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

#ifdef BTRFS_DRY
struct dry_fixture {
	int parent_fd;
	const char *parent, *path;
	uint64_t whole, leaf, sibling, base, length, sibling_base, sibling_length;
	uint64_t expected_whole, expected_leaf;
};
int media_darwin_dry(const struct dry_fixture *fixture,
    int (*check)(const struct dry_fixture *, int), int (*scan)(const struct dry_fixture *, int));
#else
/* Candidate writer admission, not enabled in the package. On success the
 * returned fd owns the kernel lock; the caller must never reopen by name. */
int media_darwin_open_formatter(const char *path);

/* Formatter-only open seam. Legacy regular-file targets remain separate
 * from device authorization; truncation is deferred until fstat. */
int media_darwin_formatter_file(const char *path, int flags, mode_t mode);
#endif

#endif
