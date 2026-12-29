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
#include <limits.h>
#include <stdio.h>
#include <string.h>

static pthread_mutex_t guard = PTHREAD_MUTEX_INITIALIZER;
static int logfd = -1;
static int pinned;
static dev_t image_dev;
static ino_t image_ino;
static uint64_t ack_ordinal;
static uint64_t handle_ordinal;
static pid_t recorder_pid;
struct handle {
	struct handle *next;
	unsigned long long value;
	uint64_t open_id;
	size_t length;
	char kind;
	char path[];
};
static struct handle *handles;
static void fatal(void);

__attribute__((constructor)) static void recorder_owner(void)
{
	const char *saved = getenv("LINUXFS_RECORD_OWNER_PID");
	char value[32], *end;
	long number;
	if (!getenv("LINUXFS_RECORD_IMAGE") && !getenv("LINUXFS_RECORD_LOG")) {
		recorder_pid = getpid();
		return;
	}
	if (!saved) {
		recorder_pid = getpid();
		snprintf(value, sizeof(value), "%ld", (long)recorder_pid);
		if (setenv("LINUXFS_RECORD_OWNER_PID", value, 1))
			fatal();
		return;
	}
	errno = 0;
	number = strtol(saved, &end, 10);
	if (errno || !*saved || *end || number <= 0 || number > INT_MAX)
		fatal();
	recorder_pid = (pid_t)number;
}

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
	/* A child cannot safely use the inherited trace lock, even when the image
	 * path has moved and this fd can no longer be identified by pathname. */
	if (getpid() != recorder_pid && (name || logname))
		fatal();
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

/* Caller holds guard. Opening the trace before any targeted disk call makes
 * an inherited or restarted recorder fail before it can change the image. */
static void ensure_log(void)
{
	const char *name;
	if (logfd < 0) {
		name = getenv("LINUXFS_RECORD_LOG");
		if (!name || (logfd = open(name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600)) < 0)
			fatal();
	}
}

/* Caller holds guard across the actual disk call and this record. A partial record fails replay's parser. */
static void record(char kind, off_t off, size_t n, const struct iovec *v, int count)
{
	unsigned char h[24] = { 'L', 'F', 'S', '1', 0 };
	size_t left = n;
	int i;
	ensure_log();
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

/* FUSE may pass a null path to fsync. Bind the successful open's handle to
 * the path while it is available, and discard that binding at release. */
static struct handle *find_handle(char kind, unsigned long long value)
{
	struct handle *h;
	for (h = handles; h; h = h->next)
		if (h->kind == kind && h->value == value)
			return h;
	return NULL;
}

void linuxfs_record_handle(char kind, unsigned long long value, const char *path)
{
	struct handle *h;
	size_t length;
	if (getpid() != recorder_pid || (kind != 'f' && kind != 'd') || !path || path[0] != '/')
		fatal();
	length = strnlen(path, 4096);
	if (length == 4096)
		fatal();
	h = malloc(sizeof(*h) + length + 1);
	if (!h)
		fatal();
	h->kind = kind;
	h->value = value;
	h->length = length;
	memcpy(h->path, path, length + 1);
	pthread_mutex_lock(&guard);
	if (find_handle(kind, value))
		fatal();
	if (handle_ordinal == UINT64_MAX)
		fatal();
	h->open_id = ++handle_ordinal;
	h->next = handles;
	handles = h;
	pthread_mutex_unlock(&guard);
}

void linuxfs_record_release(char kind, unsigned long long value)
{
	struct handle **slot, *gone;
	if (getpid() != recorder_pid)
		fatal();
	pthread_mutex_lock(&guard);
	for (slot = &handles; *slot; slot = &(*slot)->next)
		if ((*slot)->kind == kind && (*slot)->value == value)
			break;
	if (!*slot)
		fatal();
	gone = *slot;
	*slot = gone->next;
	free(gone);
	pthread_mutex_unlock(&guard);
}

/* Call after a successful guest fsync callback, while its reply has not yet
 * been sent. The guard orders the handle lookup and marker against writes and
 * flushes. This process-local recorder does not support cross-process order. */
void linuxfs_record_ack(char kind, unsigned long long value)
{
	char prefix[32];
	struct iovec parts[2];
	struct handle *h;
	int length;
	if (getpid() != recorder_pid)
		fatal();
	pthread_mutex_lock(&guard);
	h = find_handle(kind, value);
	if (!h)
		fatal();
	length = snprintf(prefix, sizeof(prefix), "%c#%llu:", kind,
	                  (unsigned long long)h->open_id);
	if (length <= 0 || (size_t)length >= sizeof(prefix))
		fatal();
	parts[0].iov_base = prefix;
	parts[0].iov_len = (size_t)length;
	parts[1].iov_base = h->path;
	parts[1].iov_len = h->length;
	if (ack_ordinal == INT64_MAX)
		fatal();
	++ack_ordinal;
	record('A', (off_t)ack_ordinal, (size_t)length + h->length, parts, 2);
	pthread_mutex_unlock(&guard);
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
		ensure_log(); \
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
		ensure_log(); \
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
		ensure_log(); \
		result = real(fd); \
		if (result == 0) record(kind, 0, 0, NULL, 0); \
		pthread_mutex_unlock(&guard); \
		return result; \
	}
FLUSH(fsync, 'F')
FLUSH(fdatasync, 'D')
