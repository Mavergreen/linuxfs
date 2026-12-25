/* spec: tools/fsrules.c fsrules_checker -- only `btrfs check --readonly DEV`, as First Aid's Verify runs it: this build never repairs */
#include "kerncompat.h"
#include <stdio.h>
#include <unistd.h>
#include "kernel-lib/sizes.h"
#include "kernel-shared/accessors.h"
#include "kernel-shared/disk-io.h"
#include "cmds/commands.h"
#include "check-darwin.h"

/* Whether PATH's superblock says its filesystem has other devices: this build reads one, the one it was given */
static int has_other_devices(const char *path)
{
	static char raw[BTRFS_SUPER_INFO_SIZE] __attribute__((aligned(4096)));
	const struct btrfs_super_block *sb = (const struct btrfs_super_block *)raw;
	int fd = open(path, O_RDONLY), more;

	if (fd < 0)
		return 0;
	more = pread(fd, raw, sizeof(raw), BTRFS_SUPER_INFO_OFFSET) == (ssize_t)sizeof(raw) &&
	       btrfs_super_magic(sb) == BTRFS_MAGIC && btrfs_super_num_devices(sb) != 1;
	close(fd);
	return more;
}

int main(int argc, char **argv)
{
	if (argc != 4 || strcmp(argv[1], "check") != 0 || strcmp(argv[2], "--readonly") != 0 || argv[3][0] == '-') {
		fprintf(stderr, "usage: btrfs check --readonly <device>\n");
		return 1;
	}
	if (has_other_devices(argv[3])) {
		printf("linuxfs checker: refusing: this btrfs volume has more than one device; use a Linux machine\n");
		return 1;
	}
	return cmd_struct_check.fn(&cmd_struct_check, argc - 1, argv + 1);
}
