/* E4: successful disk reads made by the separate lklfuse hibercheck path. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/uio.h>
#include <unistd.h>

static void record_read(int fd, off_t offset, ssize_t got)
{
	const char *image = getenv("HIBER_TRACE_IMAGE"), *trace = getenv("HIBER_TRACE");
	struct stat a, b;
	char line[96];
	int out, n, saved = errno;
	if (got <= 0 || !image || !trace)
		goto out;
	if (fstat(fd, &a) || stat(image, &b) || a.st_dev != b.st_dev || a.st_ino != b.st_ino)
		goto out;
	out = open(trace, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
	n = snprintf(line, sizeof(line), "%lld %lld\n", (long long)offset, (long long)got);
	if (out < 0 || n <= 0 || (size_t)n >= sizeof(line) || write(out, line, (size_t)n) != n || close(out))
		_exit(125);
out:
	errno = saved;
}

static void reject_image_write(int fd)
{
	const char *image = getenv("HIBER_TRACE_IMAGE");
	struct stat a, b;
	int saved = errno;
	if (image && !fstat(fd, &a) && !stat(image, &b) &&
	    a.st_dev == b.st_dev && a.st_ino == b.st_ino)
		_exit(126);
	errno = saved;
}

ssize_t write(int fd, const void *buf, size_t count)
{
	ssize_t (*real)(int, const void *, size_t) = dlsym(RTLD_NEXT, "write");
	reject_image_write(fd);
	return real(fd, buf, count);
}

ssize_t pwrite(int fd, const void *buf, size_t count, off_t offset)
{
	ssize_t (*real)(int, const void *, size_t, off_t) = dlsym(RTLD_NEXT, "pwrite");
	reject_image_write(fd);
	return real(fd, buf, count, offset);
}

ssize_t pwrite64(int fd, const void *buf, size_t count, off64_t offset)
{
	ssize_t (*real)(int, const void *, size_t, off64_t) = dlsym(RTLD_NEXT, "pwrite64");
	reject_image_write(fd);
	return real(fd, buf, count, offset);
}

ssize_t pwritev(int fd, const struct iovec *iov, int count, off_t offset)
{
	ssize_t (*real)(int, const struct iovec *, int, off_t) = dlsym(RTLD_NEXT, "pwritev");
	reject_image_write(fd);
	return real(fd, iov, count, offset);
}

ssize_t pwritev64(int fd, const struct iovec *iov, int count, off64_t offset)
{
	ssize_t (*real)(int, const struct iovec *, int, off64_t) = dlsym(RTLD_NEXT, "pwritev64");
	reject_image_write(fd);
	return real(fd, iov, count, offset);
}

int ftruncate(int fd, off_t length)
{
	int (*real)(int, off_t) = dlsym(RTLD_NEXT, "ftruncate");
	reject_image_write(fd);
	return real(fd, length);
}

int ftruncate64(int fd, off64_t length)
{
	int (*real)(int, off64_t) = dlsym(RTLD_NEXT, "ftruncate64");
	reject_image_write(fd);
	return real(fd, length);
}

int fchmod(int fd, mode_t mode)
{
	int (*real)(int, mode_t) = dlsym(RTLD_NEXT, "fchmod");
	reject_image_write(fd);
	return real(fd, mode);
}

ssize_t pread(int fd, void *buf, size_t count, off_t offset)
{
	ssize_t (*real)(int, void *, size_t, off_t) = dlsym(RTLD_NEXT, "pread");
	ssize_t got = real(fd, buf, count, offset);
	record_read(fd, offset, got);
	return got;
}

ssize_t preadv(int fd, const struct iovec *iov, int iovcnt, off_t offset)
{
	ssize_t (*real)(int, const struct iovec *, int, off_t) = dlsym(RTLD_NEXT, "preadv");
	ssize_t got = real(fd, iov, iovcnt, offset);
	record_read(fd, offset, got);
	return got;
}

ssize_t pread64(int fd, void *buf, size_t count, off64_t offset)
{
	ssize_t (*real)(int, void *, size_t, off64_t) = dlsym(RTLD_NEXT, "pread64");
	ssize_t got = real(fd, buf, count, offset);
	record_read(fd, (off_t)offset, got);
	return got;
}

ssize_t preadv64(int fd, const struct iovec *iov, int iovcnt, off64_t offset)
{
	ssize_t (*real)(int, const struct iovec *, int, off64_t) = dlsym(RTLD_NEXT, "preadv64");
	ssize_t got = real(fd, iov, iovcnt, offset);
	record_read(fd, (off_t)offset, got);
	return got;
}
