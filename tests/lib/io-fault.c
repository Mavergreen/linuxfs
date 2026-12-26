/* spec: tests/fs-test.sh First Aid, tests/xfs-format-test.sh, tests/ntfs-format-test.sh -- inserted (DYLD_INSERT_LIBRARIES) into a checker, mkfs.xfs, mkntfs or the drop build to make a system call fail.
 * IOF_FILE: the file watched. IOF_OP (read or write) of any byte of [IOF_OFF, IOF_OFF + IOF_LEN) in it fails with EIO, IOF_COUNT
 * times (0: every time), after IOF_SKIP of them went ahead; IOF_OP fsync fails its fsyncs,
 * and ioctl its DKIOCSYNCHRONIZECACHEs (on a regular file one that is let through is ENOTTY). IOF_ERRNO: the number to fail with, not EIO's.
 * IOF_SWALLOW: its writes are logged but not made, and its reads are zeros, so a small file can claim any size.
 * IOF_OP close closes it and says it failed. IOF_BLOCK: the sector size the file claims, as a disk does (DKIOCGETBLOCKSIZE). IOF_LOG gets "failed read|write|fsync|ioctl|close OFF LEN", "write OFF LEN in" for a write there that went ahead, and
 * "open rw" for each read-write open of it. IOF_OPENS: opens of it after that many fail with EBUSY, logged "failed open". IOF_PROC makes libproc's scan fail part-way: list (the second proc_listallpids), fds
 * (a second PROC_PIDLISTFDS) or fd (a proc_pidfdinfo). */
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

#define INTERPOSE(mine, real) \
	__attribute__((used)) static const struct { const void *m, *r; } ip_##real \
	__attribute__((section("__DATA,__interpose"))) = { (const void *)mine, (const void *)real }

static void note(const char *what, long long off, long long len, const char *tail)
{
	char line[128];
	const char *log = getenv("IOF_LOG");
	int fd, n;

	if (!log || (fd = open(log, O_WRONLY | O_CREAT | O_APPEND, 0644)) < 0)
		return;
	n = len < 0 ? snprintf(line, sizeof line, "%s\n", what) : snprintf(line, sizeof line, "%s %lld %lld%s\n", what, off, len, tail);
	(void)write(fd, line, (size_t)n);
	close(fd);
}

static int watched(int fd)
{
	const char *f = getenv("IOF_FILE");
	struct stat a, b;

	return f && fstat(fd, &a) == 0 && stat(f, &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino;
}

static int fails(const char *op, int fd, long long off, long long len)
{
	static int done, passed;
	const char *want = getenv("IOF_OP"), *o = getenv("IOF_OFF"), *l = getenv("IOF_LEN"), *c = getenv("IOF_COUNT"), *s = getenv("IOF_SKIP");
	long long from, count = c ? atoll(c) : 0, skip = s ? atoll(s) : 0;
	int saved = errno, hit;

	if (!want || !o || !l || !watched(fd)) {
		errno = saved;
		return 0;
	}
	from = atoll(o);
	hit = off < from + atoll(l) && off + len > from;
	if (hit && strcmp(want, op) == 0 && passed++ >= skip && (!count || done < count)) {
		done++;
		note(op[0] == 'r' ? "failed read" : op[0] == 'w' ? "failed write" : op[0] == 'i' ? "failed ioctl" : op[0] == 'c' ? "failed close" : "failed fsync", off, len, "");
		errno = getenv("IOF_ERRNO") ? atoi(getenv("IOF_ERRNO")) : EIO;
		return 1;
	}
	if (hit && op[0] == 'w')
		note("write", off, len, " in");
	errno = saved;
	return 0;
}

static int swallows(int fd)
{
	return getenv("IOF_SWALLOW") && watched(fd);
}

static ssize_t my_pread(int fd, void *b, size_t n, off_t o)
{
	if (fails("read", fd, o, (long long)n))
		return -1;
	if (!swallows(fd))
		return pread(fd, b, n, o);
	memset(b, 0, n);
	return (ssize_t)n;
}

static ssize_t my_pwrite(int fd, const void *b, size_t n, off_t o) { return fails("write", fd, o, (long long)n) ? -1 : swallows(fd) ? (ssize_t)n : pwrite(fd, b, n, o); }
static ssize_t my_read(int fd, void *b, size_t n)
{
	if (fails("read", fd, lseek(fd, 0, SEEK_CUR), (long long)n))
		return -1;
	if (!swallows(fd))
		return read(fd, b, n);
	memset(b, 0, n);
	return lseek(fd, (off_t)n, SEEK_CUR) < 0 ? -1 : (ssize_t)n;
}

static ssize_t my_write(int fd, const void *b, size_t n)
{
	if (fails("write", fd, lseek(fd, 0, SEEK_CUR), (long long)n))
		return -1;
	if (!swallows(fd))
		return write(fd, b, n);
	return lseek(fd, (off_t)n, SEEK_CUR) < 0 ? -1 : (ssize_t)n;
}

static int my_fsync(int fd)
{
	const char *o = getenv("IOF_OFF");

	return o && fails("fsync", fd, atoll(o), 1) ? -1 : fsync(fd);
}

static int my_ioctl(int fd, unsigned long request, ...)
{
	const char *o = getenv("IOF_OFF");
	va_list ap;
	void *arg;

	va_start(ap, request);
	arg = va_arg(ap, void *);
	va_end(ap);
	if (request == DKIOCGETBLOCKSIZE && getenv("IOF_BLOCK") && watched(fd)) {
		*(uint32_t *)arg = (uint32_t)atoi(getenv("IOF_BLOCK"));
		return 0;
	}
	return o && request == DKIOCSYNCHRONIZECACHE && fails("ioctl", fd, atoll(o), 1) ? -1 : ioctl(fd, request, arg);
}

/* platform: MEASURED with otool -tV on a mkntfs clang22 linked: its close is syscall(SYS_close), not libSystem's close */
static int my_syscall(int number, ...)
{
	const char *o = getenv("IOF_OFF");
	long a[7];
	va_list ap;
	size_t i;
	int failed, err, r;

	va_start(ap, number);
	for (i = 0; i < 7; i++)
		a[i] = va_arg(ap, long);
	va_end(ap);
	failed = o && number == SYS_close && fails("close", (int)a[0], atoll(o), 1);
	err = errno;
	r = syscall(number, a[0], a[1], a[2], a[3], a[4], a[5], a[6]);
	if (failed)
		errno = err;
	return failed ? -1 : r;
}

static int my_open(const char *path, int flags, ...)
{
	static int opens;
	va_list ap;
	mode_t mode = 0;
	int fd;

	if (flags & O_CREAT) {
		va_start(ap, flags);
		mode = (mode_t)va_arg(ap, int);
		va_end(ap);
	}
	fd = open(path, flags, mode);
	if (fd >= 0 && getenv("IOF_OPENS") && watched(fd) && opens++ >= atoi(getenv("IOF_OPENS"))) {
		note("failed open", 0, -1, "");
		close(fd);
		errno = EBUSY;
		return -1;
	}
	if (fd >= 0 && (flags & O_ACCMODE) == O_RDWR && watched(fd))
		note("open rw", 0, -1, "");
	return fd;
}

static int proc_fault(const char *which)
{
	const char *p = getenv("IOF_PROC");

	return p && strcmp(p, which) == 0;
}

static int my_listallpids(void *b, int n)
{
	return b && proc_fault("list") ? 0 : proc_listallpids(b, n);
}

static int my_pidinfo(int pid, int flavor, uint64_t arg, void *b, int n)
{
	if (b && flavor == PROC_PIDLISTFDS && proc_fault("fds")) {
		errno = ENOMEM;
		return 0;
	}
	return proc_pidinfo(pid, flavor, arg, b, n);
}

static int my_pidfdinfo(int pid, int fd, int flavor, void *b, int n)
{
	if (proc_fault("fd")) {
		errno = ENOMEM;
		return 0;
	}
	return proc_pidfdinfo(pid, fd, flavor, b, n);
}

INTERPOSE(my_pread, pread);
INTERPOSE(my_pwrite, pwrite);
INTERPOSE(my_read, read);
INTERPOSE(my_write, write);
INTERPOSE(my_fsync, fsync);
INTERPOSE(my_ioctl, ioctl);
INTERPOSE(my_open, open);
INTERPOSE(my_syscall, syscall);
INTERPOSE(my_listallpids, proc_listallpids);
INTERPOSE(my_pidinfo, proc_pidinfo);
INTERPOSE(my_pidfdinfo, proc_pidfdinfo);
