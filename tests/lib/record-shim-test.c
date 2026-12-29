/* A controlled disk-file write trace for record-shim-test.sh. */
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdio.h>
#include <sys/uio.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	int image, other;
	struct iovec v[2] = { { (void *)"de", 2 }, { (void *)"fgh", 3 } };
	if ((argc != 3 && argc != 4) || (image = open(argv[1], O_RDWR)) < 0 || (other = open(argv[2], O_RDWR)) < 0)
		return 2;
	if (pwrite(image, "abc", 3, 7) != 3 || (argc == 4 && rename(argv[1], argv[3])) ||
	    pwritev(image, v, 2, 20) != 5 ||
	    pwrite(other, "not-recorded", 12, 3) != 12 || fsync(other) ||
	    fdatasync(image) || fsync(image))
		return 1;
	return close(image) || close(other);
}
