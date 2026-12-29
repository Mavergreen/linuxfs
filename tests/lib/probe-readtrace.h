/* E4: trace successful probe reads by offset and returned length. Separate
 * from probe-guard.h so AddressSanitizer still owns malloc redzones. */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/types.h>
#include <unistd.h>

static __attribute__((unused)) ssize_t trace_pread(int fd, void *buf, size_t count, off_t offset)
{
	ssize_t got = pread(fd, buf, count, offset);
	const char *path;
	char line[96];
	int out, n, saved = errno;
	if (got <= 0 || !(path = getenv("PROBE_TRACE")))
		return got;
	out = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
	n = snprintf(line, sizeof(line), "%lld %lld\n", (long long)offset, (long long)got);
	if (out < 0 || n <= 0 || (size_t)n >= sizeof(line) || write(out, line, (size_t)n) != n || close(out))
		_exit(125);
	errno = saved;
	return got;
}

#define pread trace_pread
