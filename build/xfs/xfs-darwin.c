#define LINUXFS_XFS_DARWIN_C
#include "xfs-darwin.h"
#include "media-darwin.h"
#include <sys/disk.h>
#include <sys/sysctl.h>
#include <limits.h>

#define SECTOR 512

extern char *progname;

static int block_alignment;

/* libfrog/platform.h's, which libfrog/linux.c implements for Linux */
int platform_check_ismounted(char *name, char *block, struct stat *s, int verbose);
int platform_check_iswritable(char *name, char *block, struct stat *s);
void platform_set_blocksize(int fd, char *path, dev_t device, int blocksize, bool fatal);
int platform_flush_device(int fd);
void platform_findsizes(char *path, int fd, long long *sz, int *bsz);
int platform_direct_blockdev(void);
int platform_align_blockdev(void);
int platform_nproc(void);
unsigned long platform_physmem(void);

/* The disk failed a call: nothing after it is written, and the format is a failure, whatever upstream would have made of it */
static void io_stop(const char *what, int err)
{
	fflush(NULL);
	fprintf(stderr, "linuxfs formatter: the disk has read or write errors (%s: %s)\n", what,
	    err ? strerror(err) : "incomplete");
	_exit(1);
}

ssize_t xfs_darwin_pread(int fd, void *buf, size_t len, off_t off)
{
	ssize_t r = pread(fd, buf, len, off);

	if (r != (ssize_t)len)
		io_stop("read", r < 0 ? errno : 0);
	return r;
}

ssize_t xfs_darwin_pwrite(int fd, const void *buf, size_t len, off_t off)
{
	ssize_t r = pwrite(fd, buf, len, off);

	if (r != (ssize_t)len)
		io_stop("write", r < 0 ? errno : 0);
	return r;
}

ssize_t xfs_darwin_write(int fd, const void *buf, size_t len)
{
	ssize_t r = write(fd, buf, len);

	if (r != (ssize_t)len)
		io_stop("write", r < 0 ? errno : 0);
	return r;
}

int xfs_darwin_fsync(int fd)
{
	if (fsync(fd) != 0)
		io_stop("flush", errno);
	return 0;
}

/* On a block node only DKIOCSYNCHRONIZECACHE reports a disk that went away. ENOTTY is a regular file's answer */
int platform_flush_device(int fd)
{
	xfs_darwin_fsync(fd);
	if (ioctl(fd, DKIOCSYNCHRONIZECACHE) != 0 && errno != ENOTTY && errno != ENOTSUP && errno != EOPNOTSUPP)
		io_stop("cache flush", errno);
	return 0;
}

int xfs_darwin_open(const char *path, int flags, mode_t mode)
{
	return media_darwin_formatter_file(path, flags & ~O_EXCL, mode);
}

static void disk_blocks(int fd, const char *path, uint32_t *logical, uint32_t *physical, uint64_t *count)
{
	if (ioctl(fd, DKIOCGETBLOCKSIZE, logical) != 0 || ioctl(fd, DKIOCGETBLOCKCOUNT, count) != 0) {
		fprintf(stderr, "linuxfs formatter: cannot read the size of %s: %s\n", path, strerror(errno));
		exit(1);
	}
	if (ioctl(fd, DKIOCGETPHYSICALBLOCKSIZE, physical) != 0)
		*physical = *logical;
}

/* What libblkid would say of the disk. The open is the guard's, so the later writer must be the same disk */
void xfs_darwin_topology(const char *path, int *logical, int *physical)
{
	uint32_t l, p;
	uint64_t n;
	struct stat st;
	int fd = media_darwin_formatter_file(path, O_RDONLY, 0);

	if (fd < 0) {
		fprintf(stderr, "linuxfs formatter: cannot open %s: %s\n", path, strerror(errno));
		exit(1);
	}
	l = p = SECTOR;
	if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode))
		disk_blocks(fd, path, &l, &p, &n);
	close(fd);
	if (l < SECTOR || l > 4096 || (l & (l - 1)) || p < l || p > 4096 || (p & (p - 1))) {
		fprintf(stderr, "linuxfs formatter: %s has unsupported sectors (%u, %u bytes)\n", path, l, p);
		exit(1);
	}
	*logical = (int)l;
	*physical = (int)p;
}

void platform_findsizes(char *path, int fd, long long *sz, int *bsz)
{
	struct stat st;
	uint32_t l, p;
	uint64_t n;

	if (fstat(fd, &st) != 0) {
		fprintf(stderr, "%s: cannot stat %s: %s\n", progname, path, strerror(errno));
		exit(1);
	}
	if (S_ISREG(st.st_mode)) {
		*sz = st.st_size / SECTOR;
		*bsz = SECTOR;
	} else {
		disk_blocks(fd, path, &l, &p, &n);
		*sz = (long long)(n * (l / SECTOR));
		*bsz = (int)l;
	}
	if (*bsz > block_alignment)
		block_alignment = *bsz;
}

/* media_darwin_formatter_file refuses a mounted disk */
int platform_check_ismounted(char *name, char *block, struct stat *s, int verbose)
{
	(void)name, (void)block, (void)s, (void)verbose;
	return 0;
}

int platform_check_iswritable(char *name, char *block, struct stat *s)
{
	(void)name, (void)block, (void)s;
	return 0;
}

void platform_set_blocksize(int fd, char *path, dev_t device, int blocksize, bool fatal)
{
	(void)fd, (void)path, (void)device, (void)blocksize, (void)fatal;
}

int platform_direct_blockdev(void)
{
	return 1;
}

int platform_align_blockdev(void)
{
	return block_alignment ? block_alignment : getpagesize();
}

int platform_nproc(void)
{
	long n = sysconf(_SC_NPROCESSORS_ONLN);

	return n < 1 ? 1 : n > INT_MAX ? INT_MAX : (int)n;
}

unsigned long platform_physmem(void)
{
	uint64_t bytes;
	size_t len = sizeof bytes;

	if (sysctlbyname("hw.memsize", &bytes, &len, NULL, 0) != 0) {
		fprintf(stderr, "%s: can't determine memory size\n", progname);
		exit(1);
	}
	return (unsigned long)(bytes >> 10);
}

void *xfs_darwin_memalign(size_t align, size_t len)
{
	void *p;
	int err = posix_memalign(&p, align < sizeof(void *) ? sizeof(void *) : align, len);

	if (err != 0) {
		errno = err;
		return NULL;
	}
	return p;
}

void *xfs_darwin_reallocarray(void *p, size_t n, size_t size)
{
	if (size && n > SIZE_MAX / size) {
		errno = ENOMEM;
		return NULL;
	}
	return realloc(p, n * size);
}
