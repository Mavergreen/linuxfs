#include "capacity.h"
/* Included in the scout's private copy of upstream disk-io.c. */
int btrfs_scout_check_image(int fd);

static int scout_attach_tree_fd(int fp, struct btrfs_fs_info *info,
				struct btrfs_fs_devices **result, u64 sb_bytenr)
{
	struct btrfs_super_block *sb = info->super_copy;
	struct btrfs_fs_devices *devices;
	struct btrfs_device *device;
	int copy, ret;
	u64 devid;

	if (btrfs_scout_check_image(fp) < 0)
		return -errno;
	ret = btrfs_read_dev_super(fp, sb, sb_bytenr, SBREAD_TEMPORARY);
	if (ret)
		return ret;
	devid = btrfs_stack_device_id(&sb->dev_item);
	if (btrfs_super_num_devices(sb) != 1 || !devid ||
	    btrfs_super_total_bytes(sb) != scout_capacity() ||
	    btrfs_stack_device_total_bytes(&sb->dev_item) != scout_capacity() ||
	    memcmp(sb->fsid, sb->dev_item.fsid, BTRFS_FSID_SIZE) ||
	    (btrfs_super_incompat_flags(sb) & (BTRFS_FEATURE_INCOMPAT_ZONED |
					      BTRFS_FEATURE_INCOMPAT_METADATA_UUID)) ||
	    (btrfs_super_flags(sb) & (BTRFS_SUPER_FLAG_METADUMP |
				     BTRFS_SUPER_FLAG_CHANGING_FSID |
				     BTRFS_SUPER_FLAG_CHANGING_FSID_V2)))
		return -EINVAL;

	devices = calloc(1, sizeof(*devices));
	device = calloc(1, sizeof(*device));
	if (!device || !devices) {
		ret = -ENOMEM;
		goto fail;
	}
	copy = fcntl(fp, F_DUPFD_CLOEXEC, 3);
	if (copy < 0) {
		ret = -errno;
		goto fail;
	}

	INIT_LIST_HEAD(&devices->devices);
	INIT_LIST_HEAD(&devices->fs_list); /* private; never inserted into fs_uuids */
	memcpy(devices->fsid, sb->fsid, BTRFS_FSID_SIZE);
	memcpy(devices->metadata_uuid, sb->fsid, BTRFS_FSID_SIZE);
	devices->latest_devid = devices->lowest_devid = devid;
	devices->latest_bdev = devices->lowest_bdev = copy;
	devices->latest_generation = btrfs_super_generation(sb);
	devices->num_devices = devices->total_devices = 1;
	devices->chunk_alloc_policy = BTRFS_CHUNK_ALLOC_REGULAR;

	device->fs_info = info;
	device->fs_devices = devices;
	device->fd = copy;
	device->writeable = 1;
	device->devid = devid;
	device->generation = devices->latest_generation;
	device->total_devs = 1;
	device->total_bytes = scout_capacity();
	device->super_bytes_used = btrfs_super_bytes_used(sb);
	device->bytes_used = btrfs_stack_device_bytes_used(&sb->dev_item);
	memcpy(device->uuid, sb->dev_item.uuid, BTRFS_UUID_SIZE);
	list_add(&device->dev_list, &devices->devices);
	*result = devices;
	return 0;

fail:
	free(device);
	free(devices);
	return ret;
}
