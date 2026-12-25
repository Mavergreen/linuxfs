/* platform: host-agnostic */
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <lkl.h>
#include <lkl_host.h>

#define FINDER_INFO "osx.com.apple.FinderInfo"

static void report(const char *what, long r)
{
	printf("%s %ld\n", what, r < 0 ? -r : 0);
}

int main(int argc, char **argv)
{
	struct lkl_disk disk = {0};
	char mnt[256], root[300], file[300], info[32];
	int id, set;
	long r, fd;

	if (argc != 3 || (strcmp(argv[2], "set") && strcmp(argv[2], "remove"))) {
		fprintf(stderr, "usage: apfs-finderinfo IMAGE set|remove\n");
		return 2;
	}
	set = !strcmp(argv[2], "set");
	disk.fd = open(argv[1], O_RDWR);
	if (disk.fd < 0) { perror(argv[1]); return 1; }
	if (lkl_init(&lkl_host_ops) < 0 || (id = lkl_disk_add(&disk)) < 0 || lkl_start_kernel("mem=128M") < 0) {
		fprintf(stderr, "apfs-finderinfo: cannot start LKL\n");
		return 1;
	}
	r = lkl_mount_dev(id, 0, "apfs", 0, "readwrite", mnt, sizeof(mnt));
	if (r < 0) { fprintf(stderr, "apfs-finderinfo: mount: %s\n", lkl_strerror(r)); return 1; }
	snprintf(root, sizeof(root), "%s", mnt);
	snprintf(file, sizeof(file), "%s/file", mnt);
	if (set) {
		fd = lkl_sys_open(file, LKL_O_WRONLY | LKL_O_CREAT, 0644);
		if (fd < 0) { fprintf(stderr, "apfs-finderinfo: create %s: %s\n", file, lkl_strerror(fd)); return 1; }
		lkl_sys_close(fd);
		memset(info, 0, sizeof(info));
		memcpy(info, "TEXTttxt", 8);
		report("root", lkl_sys_setxattr(root, FINDER_INFO, info, sizeof(info), 0));
		report("file", lkl_sys_setxattr(file, FINDER_INFO, info, sizeof(info), 0));
	} else {
		report("root", lkl_sys_removexattr(root, FINDER_INFO));
		report("file", lkl_sys_removexattr(file, FINDER_INFO));
	}
	r = lkl_umount_dev(id, 0, 0, 1000);
	if (r < 0) { fprintf(stderr, "apfs-finderinfo: unmount: %s\n", lkl_strerror(r)); return 1; }
	lkl_sys_halt();
	lkl_disk_remove(disk);
	close(disk.fd);
	lkl_cleanup();
	return 0;
}
