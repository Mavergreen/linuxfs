#ifndef LINUXFS_WIPE_H
#define LINUXFS_WIPE_H

#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

/* Targeted stale-superblock wiper operating through the caller's held
 * descriptor callbacks. check must remain true across every chunk write. */
struct wipe_io {
	void *context;
	uint64_t length;
	uint32_t block_size;
	int (*check)(void *);
	ssize_t (*write)(void *, const void *, size_t, off_t);
	int (*flush)(void *);
};

/* Zeroes head (up to 2 MiB), Btrfs backup superblocks (64 MiB + 64 KiB and
 * 256 GiB + 64 KiB), and tail (up to 2 MiB), aligned to block_size and clamped
 * to length. Returns 0 on success, -1 on failure. */
int media_wipe_signatures(const struct wipe_io *io);

#endif
