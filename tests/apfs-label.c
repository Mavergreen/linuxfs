/* platform: host-agnostic */
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <lkl.h>
#include <lkl_host.h>

int main(int argc, char **argv)
{
	struct lkl_disk disk = {0};
	char mnt[256], label[LKL_FSLABEL_MAX];
	const char *opts = NULL;
	int flags = 0, id;
	long r, fd;

	if (argc < 3 || argc > 4 || (strcmp(argv[2], "readwrite") && strcmp(argv[2], "plain") && strcmp(argv[2], "ro"))) {
		fprintf(stderr, "usage: apfs-label IMAGE readwrite|plain|ro [NAME]\n");
		return 2;
	}
	if (!strcmp(argv[2], "readwrite"))
		opts = "readwrite";
	else if (!strcmp(argv[2], "ro"))
		flags = LKL_MS_RDONLY;
	disk.fd = open(argv[1], O_RDWR);
	if (disk.fd < 0) { perror(argv[1]); return 1; }
	if (lkl_init(&lkl_host_ops) < 0 || (id = lkl_disk_add(&disk)) < 0 || lkl_start_kernel("mem=128M") < 0) {
		fprintf(stderr, "apfs-label: cannot start LKL\n");
		return 1;
	}
	r = lkl_mount_dev(id, 0, "apfs", flags, opts, mnt, sizeof(mnt));
	if (r < 0) { fprintf(stderr, "apfs-label: mount: %s\n", lkl_strerror(r)); return 1; }
	fd = lkl_sys_open(mnt, LKL_O_RDONLY | LKL_O_DIRECTORY, 0);
	if (fd < 0) { fprintf(stderr, "apfs-label: open %s: %s\n", mnt, lkl_strerror(fd)); return 1; }
	if (argc == 4) {
		memset(label, 0, sizeof(label));
		strncpy(label, argv[3], sizeof(label) - 1);
		r = lkl_sys_ioctl(fd, LKL_FS_IOC_SETFSLABEL, (long)label);
		printf("set %ld\n", r < 0 ? -r : 0);
	}
	memset(label, 0, sizeof(label));
	r = lkl_sys_ioctl(fd, LKL_FS_IOC_GETFSLABEL, (long)label);
	if (r < 0)
		printf("get %ld\n", -r);
	else
		printf("label %s\n", label);
	lkl_sys_close(fd);
	r = lkl_umount_dev(id, 0, 0, 1000);
	if (r < 0) { fprintf(stderr, "apfs-label: unmount: %s\n", lkl_strerror(r)); return 1; }
	lkl_sys_halt();
	lkl_disk_remove(disk);
	close(disk.fd);
	lkl_cleanup();
	return 0;
}
