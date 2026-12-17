/* Guest-only writer-admission probe: acquires the lock, never writes. */
#include "media-darwin.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	int expected, fd, second, error;
	enum media_overlap layout;
	if (argc != 4 || (strcmp(argv[1], "allow") != 0 && strcmp(argv[1], "deny") != 0 &&
	    strcmp(argv[1], "deny-metadata") != 0)) return 2;
	expected = strcmp(argv[1], "allow") == 0;
	fd = open(argv[2], O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
	if (fd < 0) { perror("fixture open"); return 2; }
	layout = media_darwin_slice_layout(fd, argv[2]);
	close(fd);
	printf("%s layout=%d\n", argv[2], layout);
	if (layout != (strcmp(argv[1], "deny") == 0 ? MEDIA_OVERLAP : MEDIA_DISJOINT)) return 2;
	fd = media_darwin_open_formatter(argv[2]);
	if (fd < 0) {
		error = errno;
		printf("%s admission refused: %s (errno=%d)\n", argv[2], strerror(error), error);
		return expected || error != (strcmp(argv[1], "deny") == 0 ? EBUSY : ERANGE) ? 1 : 0;
	}
	printf("%s admitted (no write)\n", argv[2]);
	second = media_darwin_open_formatter(argv[3]);
	if (second < 0) printf("held alias %s refused: %s\n", argv[3], strerror(errno));
	else close(second);
	close(fd);
	return expected && second < 0 ? 0 : 1;
}
