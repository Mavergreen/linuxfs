/* E3: fail the Nth disk-file read, write, or flush in one lklfuse process. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <unistd.h>

static pthread_mutex_t guard = PTHREAD_MUTEX_INITIALIZER;
static dev_t image_dev;
static ino_t image_ino;
static pid_t owner;
static unsigned long long ordinal, wanted;
static int logfd = -1, detailfd = -1;
static const char *logpath, *detailpath, *op, *action, *armpath, *readcontrol;
static off_t selected_read_offset;
static size_t selected_read_length;
static int selected_read_span;

static void fatal(const char *why)
{
	static const char prefix[] = "fault-shim: ";
	(void)write(STDERR_FILENO, prefix, sizeof prefix - 1);
	(void)write(STDERR_FILENO, why, strlen(why));
	(void)write(STDERR_FILENO, "\n", 1);
	_exit(125);
}

__attribute__((constructor)) static void configure(void)
{
	const char *image = getenv("LINUXFS_FAULT_IMAGE");
	const char *n = getenv("LINUXFS_FAULT_N");
	char *end;
	struct stat st, log;
	if (!image && !getenv("LINUXFS_FAULT_LOG") && !getenv("LINUXFS_FAULT_OP") &&
	    !n && !getenv("LINUXFS_FAULT_ACTION") && !getenv("LINUXFS_FAULT_ARM") &&
	    !getenv("LINUXFS_FAULT_READ_CONTROL") &&
	    !getenv("LINUXFS_FAULT_DETAIL_LOG")) return;
	op = getenv("LINUXFS_FAULT_OP");
	action = getenv("LINUXFS_FAULT_ACTION");
	logpath = getenv("LINUXFS_FAULT_LOG");
	detailpath = getenv("LINUXFS_FAULT_DETAIL_LOG");
	armpath = getenv("LINUXFS_FAULT_ARM");
	readcontrol = getenv("LINUXFS_FAULT_READ_CONTROL");
	if (!image || !*image || !logpath || !*logpath || !op || !action || !n || !*n ||
	    (strcmp(op, "read") && strcmp(op, "write") && strcmp(op, "flush")) ||
	    (strcmp(action, "eio") && strcmp(action, "enospc") && strcmp(action, "short")) ||
	    (!strcmp(action, "short") && strcmp(op, "write")))
		fatal("incomplete or invalid configuration");
	if (readcontrol && ((strcmp(readcontrol, "sticky") && strcmp(readcontrol, "poison")) ||
	                    strcmp(op, "read") || strcmp(action, "eio")))
		fatal("invalid read control");
	errno = 0;
	wanted = strtoull(n, &end, 10);
	if (errno || *end || !wanted || stat(image, &st) || !S_ISREG(st.st_mode))
		fatal("invalid ordinal or image");
	if (armpath && (!*armpath || *armpath != '/' || !access(armpath, F_OK)))
		fatal("invalid or stale arm marker");
	if (detailpath && (!*detailpath || !strcmp(detailpath, logpath)))
		fatal("invalid detail log path");
	if (!stat(logpath, &log) && st.st_dev == log.st_dev && st.st_ino == log.st_ino)
		fatal("log is the image");
	image_dev = st.st_dev;
	image_ino = st.st_ino;
	owner = getpid();
}

static int watched(int fd)
{
	struct stat st;
	if (armpath && access(armpath, F_OK)) {
		if (errno != ENOENT) fatal("cannot inspect arm marker");
		return 0;
	}
	if (!op || fstat(fd, &st)) return 0;
	if (st.st_dev != image_dev || st.st_ino != image_ino) return 0;
	if (getpid() != owner) fatal("target call in a forked child");
	return 1;
}

/* The log opens before the first target call. A missing, reused or unwritable
 * log makes the target call fail closed. Lines are written before each call;
 * the verifier requires the requested ordinal and one matching injection. */
static void note(const char *which, const char *effect)
{
	char line[128];
	size_t left;
	const char *p;
	int n;
	if (logfd < 0) {
		logfd = open(logpath, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
		if (logfd < 0) fatal("cannot open exclusive fault log");
	}
	n = snprintf(line, sizeof line, "%llu %s %s\n", ordinal, which, effect);
	if (n <= 0 || (size_t)n >= sizeof line) fatal("fault log line too long");
	p = line;
	left = (size_t)n;
	while (left) {
		ssize_t wrote = write(logfd, p, left);
		if (wrote < 0 && errno == EINTR) continue;
		if (wrote <= 0) fatal("cannot write complete fault log");
		p += wrote;
		left -= (size_t)wrote;
	}
}

/* An optional post-call trace lets the oracle distinguish a successful retry
 * of the failed span from a different read. The fault selection log stays
 * separate and is always written before the call. */
static void detail_read(off_t off, size_t length, ssize_t result, int error)
{
	char line[160];
	const char *p;
	size_t left;
	int n;
	if (!detailpath) return;
	if (detailfd < 0) {
		detailfd = open(detailpath, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
		if (detailfd < 0) fatal("cannot open exclusive detail log");
	}
	n = snprintf(line, sizeof line, "%llu read %lld %zu %zd %d\n", ordinal,
	             (long long)off, length, result, result < 0 ? error : 0);
	if (n <= 0 || (size_t)n >= sizeof line) fatal("detail log line too long");
	p = line;
	left = (size_t)n;
	while (left) {
		ssize_t wrote = write(detailfd, p, left);
		if (wrote < 0 && errno == EINTR) continue;
		if (wrote <= 0) fatal("cannot write complete detail log");
		p += wrote;
		left -= (size_t)wrote;
	}
}

static int choose(const char *which, size_t length)
{
	int inject;
	if (ordinal == ULLONG_MAX) fatal("fault ordinal overflow");
	++ordinal;
	inject = ordinal == wanted;
	if (inject && !strcmp(action, "short") && length < 2)
		fatal("short write needs at least two bytes");
	note(which, inject ? !strcmp(action, "eio") ? "EIO" :
	                    !strcmp(action, "enospc") ? "ENOSPC" : "SHORT" : "NO_FAULT");
	if (!inject) return 0;
	if (!strcmp(action, "short")) return 2;
	errno = !strcmp(action, "eio") ? EIO : ENOSPC;
	return 1;
}

/* Controls are explicit extra injections for a live negative, never a normal
 * Nth-call trial. The selection log identifies each controlled retry. */
static int choose_read(off_t off, size_t length)
{
	int selected, same_span;
	if (!readcontrol) return choose("read", length);
	if (ordinal == ULLONG_MAX) fatal("fault ordinal overflow");
	++ordinal;
	selected = ordinal == wanted;
	if (selected) {
		selected_read_offset = off;
		selected_read_length = length;
		selected_read_span = 1;
	}
	same_span = selected_read_span && !selected &&
	            off == selected_read_offset && length == selected_read_length;
	note("read", selected ? "EIO" : same_span ?
	     !strcmp(readcontrol, "sticky") ? "CONTROL_EIO" : "CONTROL_POISON" : "NO_FAULT");
	if (selected || (same_span && !strcmp(readcontrol, "sticky"))) {
		errno = EIO;
		return 1;
	}
	return same_span ? 3 : 0;
}

#define READ_ONE(name) \
	static ssize_t (*real_##name)(int, void *, size_t, off_t); \
	static pthread_once_t once_##name = PTHREAD_ONCE_INIT; \
	static void init_##name(void) { \
		real_##name = dlsym(RTLD_NEXT, #name); \
		if (!real_##name) fatal("missing real read"); \
	} \
	ssize_t name(int fd, void *buf, size_t n, off_t off) \
	{ \
		ssize_t result; int decision, saved_errno; \
		if (pthread_once(&once_##name, init_##name)) fatal("cannot initialize real read"); \
		if (!watched(fd) || strcmp(op, "read")) return real_##name(fd, buf, n, off); \
		pthread_mutex_lock(&guard); \
		decision = choose_read(off, n); \
		result = decision == 1 ? -1 : real_##name(fd, buf, n, off); \
		if (decision == 3 && result > 0) ((unsigned char *)buf)[0] ^= 0xa5; \
		saved_errno = errno; \
		detail_read(off, n, result, saved_errno); \
		errno = saved_errno; \
		pthread_mutex_unlock(&guard); \
		return result; \
	}
READ_ONE(pread)
READ_ONE(pread64)

static size_t vector_bytes(const struct iovec *v, int count)
{
	size_t total = 0;
	int i;
	if (count < 0 || (count && !v)) fatal("invalid vector");
	for (i = 0; i < count; ++i) {
		if (v[i].iov_len > SIZE_MAX - total) fatal("vector byte count overflow");
		total += v[i].iov_len;
	}
	return total;
}

#define READ_MANY(name) \
	static ssize_t (*real_##name)(int, const struct iovec *, int, off_t); \
	static pthread_once_t once_##name = PTHREAD_ONCE_INIT; \
	static void init_##name(void) { \
		real_##name = dlsym(RTLD_NEXT, #name); \
		if (!real_##name) fatal("missing real vector read"); \
	} \
	ssize_t name(int fd, const struct iovec *v, int count, off_t off) \
	{ \
		ssize_t result; int decision, saved_errno; size_t length; \
		if (pthread_once(&once_##name, init_##name)) fatal("cannot initialize real vector read"); \
		if (!watched(fd) || strcmp(op, "read")) return real_##name(fd, v, count, off); \
		pthread_mutex_lock(&guard); \
		length = vector_bytes(v, count); \
		decision = choose_read(off, length); \
		result = decision == 1 ? -1 : real_##name(fd, v, count, off); \
		if (decision == 3 && result > 0) { \
			int i; \
			for (i = 0; i < count; ++i) if (v[i].iov_len) { \
				((unsigned char *)v[i].iov_base)[0] ^= 0xa5; \
				break; \
			} \
		} \
		saved_errno = errno; \
		detail_read(off, length, result, saved_errno); \
		errno = saved_errno; \
		pthread_mutex_unlock(&guard); \
		return result; \
	}
READ_MANY(preadv)
READ_MANY(preadv64)

#define WRITE_ONE(name) \
	static ssize_t (*real_##name)(int, const void *, size_t, off_t); \
	static pthread_once_t once_##name = PTHREAD_ONCE_INIT; \
	static void init_##name(void) { \
		real_##name = dlsym(RTLD_NEXT, #name); \
		if (!real_##name) fatal("missing real write"); \
	} \
	ssize_t name(int fd, const void *buf, size_t n, off_t off) \
	{ \
		ssize_t result; int decision; \
		if (pthread_once(&once_##name, init_##name)) fatal("cannot initialize real write"); \
		if (!watched(fd) || strcmp(op, "write")) return real_##name(fd, buf, n, off); \
		pthread_mutex_lock(&guard); \
		decision = choose("write", n); \
		result = decision == 1 ? -1 : real_##name(fd, buf, decision == 2 ? n / 2 : n, off); \
		if (decision == 2 && result != (ssize_t)(n / 2)) fatal("short write did not complete its prefix"); \
		pthread_mutex_unlock(&guard); \
		return result; \
	}
WRITE_ONE(pwrite)
WRITE_ONE(pwrite64)

static ssize_t short_pwritev(ssize_t (*real)(int, const struct iovec *, int, off_t),
	int fd, const struct iovec *v, int count, off_t off, size_t total)
{
	struct iovec *part;
	size_t left = total / 2;
	ssize_t result;
	int saved_errno;
	int i, used = 0;
	if (count < 1 || (size_t)count > SIZE_MAX / sizeof *part)
		fatal("invalid short write vector");
	part = malloc((size_t)count * sizeof *part);
	if (!part) fatal("cannot allocate short write vector");
	for (i = 0; i < count && left; ++i) {
		part[used] = v[i];
		if (part[used].iov_len > left) part[used].iov_len = left;
		left -= part[used++].iov_len;
	}
	if (left) fatal("short write vector is incomplete");
	result = real(fd, part, used, off);
	saved_errno = errno;
	free(part);
	errno = saved_errno;
	if (result != (ssize_t)(total / 2)) fatal("short vector write did not complete its prefix");
	return result;
}

#define WRITE_MANY(name) \
	static ssize_t (*real_##name)(int, const struct iovec *, int, off_t); \
	static pthread_once_t once_##name = PTHREAD_ONCE_INIT; \
	static void init_##name(void) { \
		real_##name = dlsym(RTLD_NEXT, #name); \
		if (!real_##name) fatal("missing real vector write"); \
	} \
	ssize_t name(int fd, const struct iovec *v, int count, off_t off) \
	{ \
		ssize_t result; int decision; size_t total; \
		if (pthread_once(&once_##name, init_##name)) fatal("cannot initialize real vector write"); \
		if (!watched(fd) || strcmp(op, "write")) return real_##name(fd, v, count, off); \
		pthread_mutex_lock(&guard); \
		total = vector_bytes(v, count); \
		decision = choose("write", total); \
		result = decision == 1 ? -1 : decision == 2 ? short_pwritev(real_##name, fd, v, count, off, total) : real_##name(fd, v, count, off); \
		pthread_mutex_unlock(&guard); \
		return result; \
	}
WRITE_MANY(pwritev)
WRITE_MANY(pwritev64)

#define FLUSH(name) \
	static int (*real_##name)(int); \
	static pthread_once_t once_##name = PTHREAD_ONCE_INIT; \
	static void init_##name(void) { \
		real_##name = dlsym(RTLD_NEXT, #name); \
		if (!real_##name) fatal("missing real flush"); \
	} \
	int name(int fd) \
	{ \
		int result, decision; \
		if (pthread_once(&once_##name, init_##name)) fatal("cannot initialize real flush"); \
		if (!watched(fd) || strcmp(op, "flush")) return real_##name(fd); \
		pthread_mutex_lock(&guard); \
		decision = choose("flush", 0); \
		result = decision == 1 ? -1 : real_##name(fd); \
		pthread_mutex_unlock(&guard); \
		return result; \
	}
FLUSH(fsync)
FLUSH(fdatasync)
