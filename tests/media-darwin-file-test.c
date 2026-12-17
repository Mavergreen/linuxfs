/* Tests on a caller-created private directory; never writes to a device. */
#include "media-darwin.h"

#include <assert.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	struct stat st;
	int fd;
	assert(argc == 2 && chdir(argv[1]) == 0);
	fd = media_darwin_formatter_file("image", O_RDWR | O_CREAT | O_EXCL, 0600);
	assert(fd >= 0 && write(fd, "fixture", 7) == 7 && close(fd) == 0);
	assert(symlink("image", "alias") == 0);
	assert(media_darwin_formatter_file("alias", O_RDWR | O_TRUNC, 0) < 0);
	assert(stat("image", &st) == 0 && st.st_size == 7);
	assert(media_darwin_formatter_file("/dev/null", O_RDWR, 0) < 0);
	assert(media_darwin_formatter_file("/dev/disk999999", O_RDWR | O_TRUNC, 0) < 0);
	fd = media_darwin_formatter_file("image", O_RDWR | O_TRUNC, 0);
	assert(fd >= 0 && fstat(fd, &st) == 0 && st.st_size == 0 && close(fd) == 0);
	assert(unlink("alias") == 0 && unlink("image") == 0);
	puts("regular-file creation, truncation and non-device boundary cases passed");
	return 0;
}
