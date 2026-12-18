#include "capacity.h"
/* Included in the scout's private copy of upstream mkfs/main.c. */
int btrfs_scout_check_image(int fd);
struct btrfs_fs_info *btrfs_scout_open_tree(int fd);

int btrfs_scout_format_fd(int fd)
{
	const u64 data_profile = BTRFS_MKFS_DEFAULT_DATA_ONE_DEVICE;
	const u64 metadata_profile = BTRFS_MKFS_DEFAULT_META_ONE_DEVICE;
	struct btrfs_fs_info *fs_info;
	struct btrfs_trans_handle *trans;
	struct btrfs_root *root;
	struct mkfs_allocation allocation = { .data = 0 };
	struct btrfs_mkfs_config cfg = {
		.label = scout_label(),
		.nodesize = BTRFS_MKFS_DEFAULT_NODE_SIZE,
		.sectorsize = 4096,
		.stripesize = 4096,
		.num_bytes = scout_capacity(),
		.csum_type = BTRFS_CSUM_TYPE_CRC32,
	};
	int ret;

	/* Call only from the driver that exclusively holds fd. */
	if (btrfs_scout_check_image(fd) < 0)
		return -errno;
	btrfs_config_init();
	cfg.features = btrfs_mkfs_default_features;
	cfg.leaf_data_size = __BTRFS_LEAF_DATA_SIZE(cfg.nodesize);
	if (cfg.num_bytes < btrfs_min_dev_size(cfg.nodesize, false, 0,
					      metadata_profile, data_profile))
		return -ENOSPC;

	/* The shadow starts at zero after a full blank-slice scan. */
	ret = make_btrfs(fd, &cfg);
	if (ret)
		return ret;
	fs_info = btrfs_scout_open_tree(fd);
	if (!fs_info)
		return -EIO;
	root = fs_info->fs_root;

	/* Keep the ordering from the stock single-device, non-rootdir path. */
	ret = create_metadata_block_groups(root, false, &allocation);
	if (ret)
		goto failed;
	trans = btrfs_start_transaction(root, 1);
	if (IS_ERR(trans)) {
		ret = PTR_ERR(trans);
		goto failed;
	}
	ret = create_data_block_groups(trans, root, false, &allocation);
	if (ret)
		goto failed;
	ret = make_root_dir(trans, root);
	if (ret)
		goto failed;
	ret = btrfs_commit_transaction(trans, root);
	if (ret)
		goto failed;

	trans = btrfs_start_transaction(root, 1);
	if (IS_ERR(trans)) {
		ret = PTR_ERR(trans);
		goto failed;
	}
	ret = create_raid_groups(trans, root, data_profile, metadata_profile,
				 false, &allocation);
	if (ret)
		goto failed;
	ret = btrfs_commit_transaction(trans, root);
	if (ret)
		goto failed;
	trans = btrfs_start_transaction(root, 1);
	if (IS_ERR(trans)) {
		ret = PTR_ERR(trans);
		goto failed;
	}
	ret = recow_roots(trans, root);
	if (ret)
		goto failed;
	ret = btrfs_make_subvolume(trans, BTRFS_DATA_RELOC_TREE_OBJECTID, false);
	if (ret)
		goto failed;
	ret = btrfs_commit_transaction(trans, root);
	if (ret)
		goto failed;
	ret = btrfs_rebuild_uuid_tree(fs_info);
	if (ret)
		goto failed;
	ret = cleanup_temp_chunks(fs_info, &allocation, data_profile,
				  metadata_profile, metadata_profile);
	if (ret)
		goto failed;

	fs_info->finalize_on_close = 1;
	return close_ctree(root);

failed:
	/* Do not call the committing close routine after a failed transaction.
	 * This is a one-shot process, with no delivery of an image on failure. */
	(void)btrfs_close_devices(fs_info->fs_devices);
	return ret;
}
