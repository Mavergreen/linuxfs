/* spec: tests/probe-test.sh -- included first in a build of tools/probe.c: each buffer malloc returns begins where an unreadable page
 * ends, so a read before it kills the probe, and the bytes pread returns are totalled into the file PROBE_READS names at exit. */
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <sys/types.h>
#include <unistd.h>

#ifndef MAP_ANONYMOUS
#define MAP_ANONYMOUS MAP_ANON
#endif

static unsigned long long guard_reads;

static void guard_report(void)
{
	const char *p = getenv("PROBE_READS");
	FILE *f = p ? fopen(p, "w") : NULL;

	if (f) {
		fprintf(f, "%llu\n", guard_reads);
		fclose(f);
	}
}

static __attribute__((unused)) void *guard_malloc(size_t n)
{
	size_t page = (size_t)getpagesize();
	char *p = mmap(NULL, page + n, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);

	return p == MAP_FAILED || mprotect(p, page, PROT_NONE) != 0 ? NULL : p + page;
}

static __attribute__((unused)) void guard_free(void *p)
{
	(void)p;
}

static __attribute__((unused)) ssize_t guard_pread(int fd, void *b, size_t n, off_t o)
{
	static int once;
	ssize_t r = pread(fd, b, n, o);

	if (!once++)
		atexit(guard_report);
	if (r > 0)
		guard_reads += (unsigned long long)r;
	return r;
}

#define malloc(n) guard_malloc(n)
#define free(p) guard_free(p)
#define pread guard_pread
