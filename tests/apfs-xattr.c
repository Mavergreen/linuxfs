/* platform: host-agnostic */
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <lkl.h>
#include <lkl_host.h>

static void report(const char *what, const char *path, const char *name, long r)
{
	long len = lkl_sys_getxattr(path, name, NULL, 0);

	if (len < 0)
		printf("%s %ld -\n", what, r < 0 ? -r : 0);
	else
		printf("%s %ld %ld\n", what, r < 0 ? -r : 0, len);
}

int main(int argc, char **argv)
{
	struct lkl_disk disk = {0};
	char mnt[256], file[300], name[256], *value = NULL;
	long size = 0, r, fd;
	int id, set;

	if (argc < 4 || argc > 5 || (strcmp(argv[2], "set") && strcmp(argv[2], "remove")) ||
	    (!strcmp(argv[2], "set")) != (argc == 5)) {
		fprintf(stderr, "usage: apfs-xattr IMAGE set NAME SIZE | apfs-xattr IMAGE remove NAME\n");
		return 2;
	}
	set = !strcmp(argv[2], "set");
	snprintf(name, sizeof(name), "osx.%s", argv[3]);
	if (set) {
		size = atol(argv[4]);
		value = calloc(1, size + 1);
		if (!value) return 1;
		memset(value, 'x', size);
	}
	disk.fd = open(argv[1], O_RDWR);
	if (disk.fd < 0) { perror(argv[1]); return 1; }
	if (lkl_init(&lkl_host_ops) < 0 || (id = lkl_disk_add(&disk)) < 0 || lkl_start_kernel("mem=128M") < 0) {
		fprintf(stderr, "apfs-xattr: cannot start LKL\n");
		return 1;
	}
	r = lkl_mount_dev(id, 0, "apfs", 0, "readwrite", mnt, sizeof(mnt));
	if (r < 0) { fprintf(stderr, "apfs-xattr: mount: %s\n", lkl_strerror(r)); return 1; }
	snprintf(file, sizeof(file), "%s/file", mnt);
	if (set) {
		fd = lkl_sys_open(file, LKL_O_WRONLY | LKL_O_CREAT, 0644);
		if (fd < 0) { fprintf(stderr, "apfs-xattr: create %s: %s\n", file, lkl_strerror(fd)); return 1; }
		lkl_sys_close(fd);
		report("root", mnt, name, lkl_sys_setxattr(mnt, name, value, size, 0));
		report("file", file, name, lkl_sys_setxattr(file, name, value, size, 0));
	} else {
		report("root", mnt, name, lkl_sys_removexattr(mnt, name));
		report("file", file, name, lkl_sys_removexattr(file, name));
	}
	r = lkl_umount_dev(id, 0, 0, 1000);
	if (r < 0) { fprintf(stderr, "apfs-xattr: unmount: %s\n", lkl_strerror(r)); return 1; }
	lkl_sys_halt();
	lkl_disk_remove(disk);
	close(disk.fd);
	lkl_cleanup();
	free(value);
	return 0;
}
