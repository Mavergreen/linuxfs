#include "media.h"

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
