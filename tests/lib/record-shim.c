/* E1: record successful disk-image writes and flush boundaries for crash-prefix replay on Linux. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <unistd.h>
#include <fcntl.h>

static pthread_mutex_t guard = PTHREAD_MUTEX_INITIALIZER;
static int logfd = -1;
static int pinned;
static dev_t image_dev;
static ino_t image_ino;

static void fatal(void)
{
	static const char msg[] = "record-shim: cannot keep a complete write trace\n";
	(void)write(STDERR_FILENO, msg, sizeof(msg) - 1);
	_exit(125);
}

static int target(int fd)
{
	const char *name = getenv("LINUXFS_RECORD_IMAGE");
	const char *logname = getenv("LINUXFS_RECORD_LOG");
	struct stat a, b, log;
	int yes = 0;
	if (!name || fstat(fd, &a))
		return 0;
	pthread_mutex_lock(&guard);
	if (!pinned && stat(name, &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino) {
		image_dev = a.st_dev;
		image_ino = a.st_ino;
		pinned = 1;
	}
	if (pinned)
		yes = a.st_dev == image_dev && a.st_ino == image_ino;
	pthread_mutex_unlock(&guard);
	if (yes && logname && stat(logname, &log) == 0 &&
	    a.st_dev == log.st_dev && a.st_ino == log.st_ino)
		fatal();
	return yes;
}

static void put64(unsigned char *p, uint64_t v)
{
	int i;
	for (i = 0; i != 8; ++i) {
		p[i] = (unsigned char)v;
		v >>= 8;
	}
}

static void exact(const void *data, size_t n)
{
	const unsigned char *p = data;
	while (n) {
		ssize_t wrote = write(logfd, p, n);
		if (wrote < 0 && errno == EINTR)
			continue;
		if (wrote <= 0)
			fatal();
		p += wrote;
		n -= (size_t)wrote;
	}
}

/* Caller holds guard across the actual disk call and this record. A partial record fails replay's parser. */
static void record(char kind, off_t off, size_t n, const struct iovec *v, int count)
{
	unsigned char h[24] = { 'L', 'F', 'S', '1', 0 };
	const char *name;
	size_t left = n;
	int i;
	if (logfd < 0) {
		name = getenv("LINUXFS_RECORD_LOG");
		if (!name || (logfd = open(name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600)) < 0)
			fatal();
	}
	h[4] = (unsigned char)kind;
	put64(h + 8, (uint64_t)off);
	put64(h + 16, (uint64_t)n);
	exact(h, sizeof(h));
	for (i = 0; i < count && left; ++i) {
		size_t take = v[i].iov_len < left ? v[i].iov_len : left;
		exact(v[i].iov_base, take);
		left -= take;
	}
	if (left)
		fatal();
}

#define WRITE_ONE(name) \
	ssize_t name(int fd, const void *buf, size_t n, off_t off) \
	{ \
		static ssize_t (*real)(int, const void *, size_t, off_t); \
		ssize_t result; \
		struct iovec v = { (void *)buf, n }; \
		if (!real) real = dlsym(RTLD_NEXT, #name); \
		if (!target(fd)) return real(fd, buf, n, off); \
		pthread_mutex_lock(&guard); \
		result = real(fd, buf, n, off); \
		if (result > 0) record('W', off, (size_t)result, &v, 1); \
		pthread_mutex_unlock(&guard); \
		return result; \
	}
WRITE_ONE(pwrite)
WRITE_ONE(pwrite64)

#define WRITE_MANY(name) \
	ssize_t name(int fd, const struct iovec *v, int count, off_t off) \
	{ \
		static ssize_t (*real)(int, const struct iovec *, int, off_t); \
		ssize_t result; \
		if (!real) real = dlsym(RTLD_NEXT, #name); \
		if (!target(fd)) return real(fd, v, count, off); \
		pthread_mutex_lock(&guard); \
		result = real(fd, v, count, off); \
		if (result > 0) record('W', off, (size_t)result, v, count); \
		pthread_mutex_unlock(&guard); \
		return result; \
	}
WRITE_MANY(pwritev)
WRITE_MANY(pwritev64)

#define FLUSH(name, kind) \
	int name(int fd) \
	{ \
		static int (*real)(int); \
		int result; \
		if (!real) real = dlsym(RTLD_NEXT, #name); \
		if (!target(fd)) return real(fd); \
		pthread_mutex_lock(&guard); \
		result = real(fd); \
		if (result == 0) record(kind, 0, 0, NULL, 0); \
		pthread_mutex_unlock(&guard); \
		return result; \
	}
FLUSH(fsync, 'F')
FLUSH(fdatasync, 'D')
