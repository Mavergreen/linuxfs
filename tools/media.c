#include "media.h"

#include <string.h>

static int valid_extent(struct media_extent e)
{
	return e.backing && e.length && e.length <= UINT64_MAX - e.offset;
}

enum media_overlap media_mount_overlap(struct media_extent target,
    const struct media_extent *mounts, size_t count)
{
	enum media_overlap result = MEDIA_DISJOINT;
	size_t i;

	if (!valid_extent(target) || (count && !mounts))
		return MEDIA_UNKNOWN;
	for (i = 0; i < count; i++) {
		struct media_extent m = mounts[i];

		if (!valid_extent(m)) {
			result = MEDIA_UNKNOWN;
			continue;
		}
		if (target.backing == m.backing && target.offset < m.offset + m.length &&
		    m.offset < target.offset + target.length)
			return MEDIA_OVERLAP;
	}
	return result;
}

enum media_overlap media_slice_overlaps_sibling(struct media_extent target,
    const struct media_extent *siblings, size_t count)
{
	size_t i;
	if (count && !siblings) return MEDIA_UNKNOWN;
	for (i = 0; i < count; i++) {
		if (siblings[i].backing != target.backing) return MEDIA_UNKNOWN;
	}
	return media_mount_overlap(target, siblings, count);
}

int media_valid_block_size(uint32_t block)
{
	return block >= 512 && block <= 4096 && (block & (block - 1)) == 0;
}

int media_is_supported_scheme(const char *cls)
{
	return cls && (strcmp(cls, "IOGUIDPartitionScheme") == 0 ||
	    strcmp(cls, "IOFDiskPartitionScheme") == 0 ||
	    strcmp(cls, "IOApplePartitionScheme") == 0);
}

int media_is_virtual_stack_class(const char *cls)
{
	return cls && (strncmp(cls, "CoreStorage", 11) == 0 ||
	    strncmp(cls, "AppleRAID", 9) == 0 ||
	    strncmp(cls, "AppleLVM", 8) == 0);
}

int media_is_ignored_mount_type(const char *fstype)
{
	return fstype && (strcmp(fstype, "devfs") == 0 ||
	    strcmp(fstype, "autofs") == 0 ||
	    strcmp(fstype, "mtmfs") == 0 ||
	    strcmp(fstype, "nfs") == 0 ||
	    strcmp(fstype, "smbfs") == 0 ||
	    strcmp(fstype, "afpfs") == 0 ||
	    strcmp(fstype, "webdav") == 0);
}
