#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include "media-darwin.h"

/* A disk's block size (reads are in whole blocks); 1 for anything else */
static size_t block_of(int fd)
{
	struct stat st;
	uint32_t b;

	if (fstat(fd, &st) != 0 || !(S_ISCHR(st.st_mode) || S_ISBLK(st.st_mode)) || ioctl(fd, DKIOCGETBLOCKSIZE, &b) != 0 || !b)
		return 1;
	return b;
}

static ssize_t read_all(int fd, char *buf, size_t len, off_t off)
{
	size_t done = 0;

	while (done < len) {
		ssize_t r = pread(fd, buf + done, len - done, off + (off_t)done);

		if (r < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		if (r == 0)
			break;
		done += (size_t)r;
	}
	return (ssize_t)done;
}

/* pread, in whole device blocks: the blocks holding [off, off + len) are read and the asked part copied */
ssize_t apfsck_darwin_pread(int fd, void *buf, size_t len, off_t off)
{
	size_t b = block_of(fd), lead, span;
	off_t start;
	char *tmp;
	ssize_t r;

	if (off < 0) {
		errno = EINVAL;
		return -1;
	}
	if (b == 1 || (off % (off_t)b == 0 && len % b == 0))
		return read_all(fd, buf, len, off);
	start = off - off % (off_t)b;
	lead = (size_t)(off - start);
	if (len > SIZE_MAX - lead - b) {
		errno = EINVAL;
		return -1;
	}
	span = (lead + len + b - 1) / b * b;
	tmp = malloc(span);
	if (!tmp)
		return -1;
	r = read_all(fd, tmp, span, start);
	if (r >= 0) {
		r = r > (ssize_t)lead ? r - (ssize_t)lead : 0;
		if ((size_t)r > len)
			r = (ssize_t)len;
		memcpy(buf, tmp + lead, (size_t)r);
	}
	free(tmp);
	return r;
}

/* A private, read-only "mapping": the bytes read into memory (zeros past the end of the device); anonymous ones are zeros */
void *apfsck_darwin_mmap(void *addr, size_t len, int prot, int flags, int fd, off_t off)
{
	char *p;
	ssize_t r;

	(void)addr;
	if (len == 0 || (prot & PROT_WRITE) || !(flags & MAP_PRIVATE)) {
		errno = EINVAL;
		return MAP_FAILED;
	}
	p = calloc(1, len);
	if (!p)
		return MAP_FAILED;
	if (flags & MAP_ANON)
		return p;
	r = apfsck_darwin_pread(fd, p, len, off);
	if (r < 0) {
		free(p);
		return MAP_FAILED;
	}
	return p;
}

int apfsck_darwin_munmap(void *addr, size_t len)
{
	(void)len;
	free(addr);
	return 0;
}

int apfsck_darwin_open(const char *path, int flags)
{
	return media_darwin_checker_file(path, flags, 0);
}

void apfsck_darwin_not_checked(const char *feature)
{
	static const char *said[128];
	size_t i;

	for (i = 0; i < sizeof said / sizeof said[0] && said[i]; i++)
		if (strcmp(said[i], feature) == 0)
			return;
	if (i == sizeof said / sizeof said[0])
		return;
	said[i] = feature;
	printf("linuxfs checker: not checked: %s\n", feature);
}

int apfsck_darwin_size(int fd, unsigned long long *bytes)
{
	uint64_t count;
	uint32_t size;
	struct stat st;

	if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode)) {
		*bytes = (unsigned long long)st.st_size;
		return 0;
	}
	if (ioctl(fd, DKIOCGETBLOCKCOUNT, &count) != 0 || ioctl(fd, DKIOCGETBLOCKSIZE, &size) != 0)
		return -1;
	*bytes = count * size;
	return 0;
}
