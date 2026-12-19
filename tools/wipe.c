#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif

#include "wipe.h"

#include <errno.h>

enum {
	WIPE_BUF_ALIGN = 4096,
	WIPE_CHUNK = 131072
};

#define WIPE_HEAD_BYTES (2ULL * 1024ULL * 1024ULL)
#define WIPE_TAIL_BYTES (2ULL * 1024ULL * 1024ULL)
#define WIPE_BTRFS_BACKUP1 (64ULL * 1024ULL * 1024ULL)
#define WIPE_BTRFS_BACKUP2 (256ULL * 1024ULL * 1024ULL * 1024ULL)
#define WIPE_BTRFS_WINDOW (64ULL * 1024ULL)

static unsigned char zero_buf[WIPE_CHUNK] __attribute__((aligned(WIPE_BUF_ALIGN)));

struct wipe_region {
	uint64_t start;
	uint64_t end;
};

static int valid_block_size(uint32_t block_size)
{
	return block_size >= 512 && block_size <= 4096 &&
	    (block_size & (block_size - 1)) == 0;
}

static void add_region(struct wipe_region *regions, size_t *count,
    uint64_t start, uint64_t end, uint64_t length, uint32_t block_size)
{
	uint64_t mask = (uint64_t)block_size - 1;

	if (start >= length || start >= end)
		return;
	if (end > length)
		end = length;
	start &= ~mask;
	end &= ~mask;
	if (start >= end)
		return;
	regions[(*count)++] = (struct wipe_region){start, end};
}

static size_t build_regions(struct wipe_region regions[4], uint64_t length,
    uint32_t block_size)
{
	uint64_t tail_len = length < WIPE_TAIL_BYTES ? length : WIPE_TAIL_BYTES;
	size_t count = 0;
	size_t merged = 0;
	size_t i;

	add_region(regions, &count, 0, WIPE_HEAD_BYTES, length, block_size);
	add_region(regions, &count, WIPE_BTRFS_BACKUP1,
	    WIPE_BTRFS_BACKUP1 + WIPE_BTRFS_WINDOW, length, block_size);
	add_region(regions, &count, WIPE_BTRFS_BACKUP2,
	    WIPE_BTRFS_BACKUP2 + WIPE_BTRFS_WINDOW, length, block_size);
	add_region(regions, &count, length - tail_len, length, length, block_size);

	if (count == 0)
		return 0;

	for (i = 1; i < count; i++) {
		struct wipe_region key = regions[i];
		size_t j = i;

		while (j > 0 && (regions[j - 1].start > key.start ||
		    (regions[j - 1].start == key.start &&
		    regions[j - 1].end > key.end))) {
			regions[j] = regions[j - 1];
			j--;
		}
		regions[j] = key;
	}

	for (i = 1; i < count; i++) {
		if (regions[i].start <= regions[merged].end) {
			if (regions[i].end > regions[merged].end)
				regions[merged].end = regions[i].end;
		} else {
			regions[++merged] = regions[i];
		}
	}

	return merged + 1;
}

int media_wipe_signatures(const struct wipe_io *io)
{
	struct wipe_region regions[4];
	size_t count;
	size_t i;

	if (!io || !io->check || !io->write || !io->flush)
		return -1;
	if (!valid_block_size(io->block_size))
		return -1;
	if (io->length < io->block_size || io->length > (uint64_t)INT64_MAX)
		return -1;

	count = build_regions(regions, io->length, io->block_size);
	if (count == 0)
		return -1;

	for (i = 0; i < count; i++) {
		uint64_t pos = regions[i].start;

		while (pos < regions[i].end) {
			uint64_t rem = regions[i].end - pos;
			size_t chunk = rem > WIPE_CHUNK ? WIPE_CHUNK : (size_t)rem;
			ssize_t wrote;

			do {
				if (!io->check(io->context))
					return -1;
				errno = 0;
				wrote = io->write(io->context, zero_buf, chunk,
				    (off_t)pos);
			} while (wrote == -1 && errno == EINTR);

			if (wrote != (ssize_t)chunk)
				return -1;
			pos += chunk;
		}
	}

	return io->flush(io->context) == 0 ? 0 : -1;
}
