#ifndef LINUXFS_MEDIA_H
#define LINUXFS_MEDIA_H

#include <stddef.h>
#include <stdint.h>

/* Only verified byte ranges in independently backed address spaces. Equal
 * backing IDs compare offsets in the same address space. Zero is unresolved. */
struct media_extent {
	uint64_t backing;
	uint64_t offset;
	uint64_t length;
};

enum media_overlap {
	MEDIA_UNKNOWN = -1,
	MEDIA_DISJOINT = 0,
	MEDIA_OVERLAP = 1
};

/* Given a complete snapshot. Represent an unbound relevant row with a zero
 * backing ID; only omit rows proven not to use these address spaces. */
enum media_overlap media_mount_overlap(struct media_extent target,
    const struct media_extent *mounts, size_t count);

/* The caller supplies every sibling on the target's backing store. A row
 * on another backing store is inconsistent with that inventory. */
enum media_overlap media_slice_overlaps_sibling(struct media_extent target,
    const struct media_extent *siblings, size_t count);

/* Policy helpers shared by the Darwin safety gate and host-agnostic tests. */
int media_valid_block_size(uint32_t block);
int media_is_supported_scheme(const char *cls);
int media_is_virtual_stack_class(const char *cls);
int media_is_ignored_mount_type(const char *fstype);

#endif
