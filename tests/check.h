/* platform: host-agnostic -- assert() for a C test that includes it instead of assert.h: each place that holds is a check of its own, told the first time it
 * is reached, "ok N - FILE:LINE EXPRESSION", so that tests/FLOORS sees one taken away; one that does not hold says so and aborts. errno is as it was,
 * since mocks assert too */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>

static int checks_made;

static inline void check_made(int held, const char *file, int line, const char *what)
{
	int e = errno;
	const char *slash;

	for (slash = file; *file; file++)
		if (*file == '/')
			slash = file + 1;
	printf("%sok %d - %s:%d %s\n", held ? "" : "not ", ++checks_made, slash, line, what);
	fflush(stdout);
	if (!held)
		abort();
	errno = e;
}

static inline int checks_done(void)
{
	printf("1..%d\n", checks_made);
	return 0;
}

#define assert(x) \
	__extension__({ \
		static int told; \
		int held = !!(x); \
		if (!told || !held) \
			check_made(held, __FILE__, __LINE__, #x); \
		told = 1; \
	})
