/* spec: build/btrfs/check.sh -- what btrfs check needs from btrfs-progs' Linux-only common/ files, for one device on 10.9 */
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <time.h>
#include "kerncompat.h"
#include "common/task-utils.h"
#include "common/device-utils.h"
#include "check-darwin.h"
#include "media-darwin.h"

#undef pread

static void io_stop(void)
{
	printf("\nlinuxfs checker: the disk has read errors.\n");
	fflush(NULL);
	_exit(8);
}

/* spec: docs/DETAILS.md "First Aid" -- btrfs check reads a duplicated block's other copy after a failed read, and says no error found */
ssize_t btrfs_check_darwin_pread(int fd, void *buf, size_t len, off_t off)
{
	static int failed;
	ssize_t r = pread(fd, buf, len, off);
	int err = errno;

	if (r < 0 && !failed++ && atexit(io_stop) != 0)
		io_stop();
	errno = err;
	return r;
}

int btrfs_check_darwin_open(const char *path, int flags, ...)
{
	va_list ap;
	mode_t mode = 0;

	if (flags & O_CREAT) {
		va_start(ap, flags);
		mode = (mode_t)va_arg(ap, int);
		va_end(ap);
	}
	return media_darwin_checker_file(path, flags, mode);
}

off_t btrfs_check_darwin_size(int fd)
{
	struct stat st;

	if (fstat(fd, &st) != 0)
		return -1;
	return (off_t)device_get_partition_size_fd_stat(fd, &st);
}

u64 device_get_partition_size_fd_stat(int fd, const struct stat *st)
{
	uint64_t count;
	uint32_t size;

	if (S_ISREG(st->st_mode))
		return (u64)st->st_size;
	if (ioctl(fd, DKIOCGETBLOCKCOUNT, &count) != 0 || ioctl(fd, DKIOCGETBLOCKSIZE, &size) != 0)
		return 0;
	return count * size;
}

int device_get_queue_param(const char *file, const char *param, char *buf, size_t len)
{
	(void)file; (void)param; (void)buf; (void)len;
	return 0;
}

int btrfs_scan_devices(int verbose)
{
	(void)verbose;
	return 0;
}

int check_mounted(const char *file)
{
	(void)file;
	return 0;
}

int lookup_path_rootid(int fd, u64 *rootid)
{
	(void)fd; (void)rootid;
	return -ENOTSUP;
}

int btrfs_util_subvolume_is_valid(const char *path)
{
	(void)path;
	return 1;
}

int sysfs_open_file(const char *name)
{
	(void)name;
	return -ENOENT;
}

int sysfs_read_file(int fd, char *buf, size_t size)
{
	(void)fd; (void)buf; (void)size;
	return -ENOENT;
}

struct task_info *task_init(void *(*threadfn)(void *), int (*postfn)(void *), void *thread_private)
{
	struct task_info *info = calloc(1, sizeof(*info));

	if (info) {
		info->threadfn = threadfn;
		info->postfn = postfn;
		info->private_data = thread_private;
	}
	return info;
}

int task_start(struct task_info *info, time_t *start_time, u64 *item_count)
{
	(void)info; (void)item_count;
	if (start_time)
		*start_time = time(NULL);
	return 0;
}

void task_stop(struct task_info *info) { (void)info; }
void task_deinit(struct task_info *info) { free(info); }
int task_period_start(struct task_info *info, unsigned int period_ms) { (void)info; (void)period_ms; return 0; }
void task_period_wait(struct task_info *info) { (void)info; }
