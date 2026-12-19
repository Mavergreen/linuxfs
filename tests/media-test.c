#include <assert.h>
#include <stdint.h>
#include <stdio.h>

#include "media.h"

int main(void)
{
	/* Facts here are already verified by the caller, not guessed from BSD names. */
	const struct media_extent mounted = {1, 10, 10};
	const struct media_extent whole = {1, 0, 30};
	const struct media_extent sibling = {1, 20, 10};
	const struct media_extent corrupt_sibling = {1, 19, 10};
	const struct media_extent unbound = {0, 0, 0};
	const struct media_extent wrap = {1, UINT64_MAX - 1, 4};
	const struct media_extent other = {2, 0, 30};
	const struct media_extent mixed[] = {unbound, mounted};

	assert(media_mount_overlap(mounted, &mounted, 1) == MEDIA_OVERLAP);
	assert(media_mount_overlap(whole, &mounted, 1) == MEDIA_OVERLAP);
	assert(media_mount_overlap(mounted, &whole, 1) == MEDIA_OVERLAP);
	assert(media_mount_overlap(sibling, &mounted, 1) == MEDIA_DISJOINT);
	assert(media_mount_overlap(corrupt_sibling, &mounted, 1) == MEDIA_OVERLAP);
	assert(media_mount_overlap(other, &mounted, 1) == MEDIA_DISJOINT);
	assert(media_mount_overlap(whole, &unbound, 1) == MEDIA_UNKNOWN);
	assert(media_mount_overlap(whole, &wrap, 1) == MEDIA_UNKNOWN);
	assert(media_mount_overlap(wrap, &mounted, 1) == MEDIA_UNKNOWN);
	assert(media_mount_overlap(whole, mixed, 2) == MEDIA_OVERLAP);
	assert(media_mount_overlap(sibling, mixed, 2) == MEDIA_UNKNOWN);
	assert(media_mount_overlap(whole, NULL, 1) == MEDIA_UNKNOWN);
	assert(media_mount_overlap(whole, NULL, 0) == MEDIA_DISJOINT);
	/* A writer needs a separate, complete sibling inventory, independent of mounts. */
	assert(media_slice_overlaps_sibling(sibling, &mounted, 1) == MEDIA_DISJOINT);
	assert(media_slice_overlaps_sibling(corrupt_sibling, &mounted, 1) == MEDIA_OVERLAP);
	assert(media_slice_overlaps_sibling(sibling, &unbound, 1) == MEDIA_UNKNOWN);
	assert(media_slice_overlaps_sibling(sibling, &other, 1) == MEDIA_UNKNOWN);
	assert(media_slice_overlaps_sibling(sibling, mixed, 2) == MEDIA_UNKNOWN);
	assert(media_slice_overlaps_sibling(sibling, NULL, 0) == MEDIA_DISJOINT);
	assert(media_valid_block_size(512));
	assert(media_valid_block_size(1024));
	assert(media_valid_block_size(2048));
	assert(media_valid_block_size(4096));
	assert(!media_valid_block_size(0));
	assert(!media_valid_block_size(256));
	assert(!media_valid_block_size(1536));
	assert(!media_valid_block_size(8192));
	assert(media_is_supported_scheme("IOGUIDPartitionScheme"));
	assert(media_is_supported_scheme("IOFDiskPartitionScheme"));
	assert(media_is_supported_scheme("IOApplePartitionScheme"));
	assert(!media_is_supported_scheme("IOAppleLabelScheme"));
	assert(!media_is_supported_scheme(NULL));
	assert(media_is_virtual_stack_class("CoreStorageLogical"));
	assert(media_is_virtual_stack_class("CoreStoragePhysical"));
	assert(media_is_virtual_stack_class("AppleRAIDMirrorSet"));
	assert(media_is_virtual_stack_class("AppleRAIDMember"));
	assert(media_is_virtual_stack_class("AppleLVMVolume"));
	assert(!media_is_virtual_stack_class("IOBlockStorageDriver"));
	assert(!media_is_virtual_stack_class(NULL));
	assert(media_is_ignored_mount_type("devfs"));
	assert(media_is_ignored_mount_type("autofs"));
	assert(media_is_ignored_mount_type("mtmfs"));
	assert(media_is_ignored_mount_type("nfs"));
	assert(media_is_ignored_mount_type("smbfs"));
	assert(media_is_ignored_mount_type("afpfs"));
	assert(media_is_ignored_mount_type("webdav"));
	assert(!media_is_ignored_mount_type("hfs"));
	assert(!media_is_ignored_mount_type("msdos"));
	assert(!media_is_ignored_mount_type("exfat"));
	assert(!media_is_ignored_mount_type("ntfs"));
	assert(!media_is_ignored_mount_type("macfuse_ext4"));
	assert(!media_is_ignored_mount_type(NULL));
	puts("media extent and gate policy helper cases passed");
	return 0;
}
