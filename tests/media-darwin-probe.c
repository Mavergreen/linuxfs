/* Read-only integration driver; never use its exit status to authorize a write. */
/* spec: tools/media-darwin.c media_darwin_open_formatter -- mounts= is what it asks, mount_overlap with 0; media_darwin_mount_overlap says unknown
 * whenever a journaled HFS+ volume is mounted, as the startup volume is */
#include "media-darwin.c"

#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	int i;
	for (i = 1; i < argc; i++) {
		int fd = open(argv[i], O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
		enum media_overlap result = MEDIA_UNKNOWN, layout = MEDIA_UNKNOWN;
		if (fd >= 0) {
			result = mount_overlap(fd, argv[i], 0);
			layout = media_darwin_slice_layout(fd, argv[i]);
			close(fd);
		}
		printf("%s mounts=%s slices=%s\n", argv[i], result == MEDIA_OVERLAP ? "overlap" :
		    result == MEDIA_DISJOINT ? "disjoint" : "unknown", layout == MEDIA_OVERLAP ? "overlap" :
		    layout == MEDIA_DISJOINT ? "disjoint" : "unknown");
	}
	return 0;
}
