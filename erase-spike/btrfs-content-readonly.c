/* Only reads. Does not link the formatter or its writable-lock helper. */
#include "btrfs-device-content.h"
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define SCOUT_GETBASE _IOR('d', 73, uint64_t)
#define PROBE_LENGTH (UINT64_C(64) * 1024 * 1024)

static ssize_t read_at(void *context, void *bytes, size_t n, off_t offset)
{
    return pread(*(const int *)context, bytes, n, offset);
}

static int describe(int fd, uint64_t *base, uint64_t *length)
{
    uint64_t count;
    uint32_t logical, physical;
    if (ioctl(fd, SCOUT_GETBASE, base) < 0 || ioctl(fd, DKIOCGETBLOCKSIZE, &logical) < 0 ||
        ioctl(fd, DKIOCGETPHYSICALBLOCKSIZE, &physical) < 0 || ioctl(fd, DKIOCGETBLOCKCOUNT, &count) < 0)
        return 0;
    if (logical != SCOUT_SECTOR || physical != SCOUT_SECTOR || !count || count > INT64_MAX / logical)
        return 0;
    *length = count * logical;
    return *base <= INT64_MAX - *length && *base % logical == 0;
}

int main(int argc, char **argv)
{
    static const char prefix[] = "linuxfs-content-end:";
    unsigned char marker[SCOUT_SECTOR] = {0};
    const char *nonce = getenv("LINUXFS_ERASE_SPIKE_NONCE"), *expect, *path;
    uint64_t base, length, after_base, after_length, expected_base;
    struct stat st;
    char *end;
    int fd, result, saved;

    if (argc != 4 || !nonce || strlen(nonce) != 64 || strspn(nonce, "0123456789abcdef") != 64)
        return 2;
    path = argv[1];
    expect = argv[3];
    if (strcmp(expect, "zero") && strcmp(expect, "tail"))
        return 2;
    memcpy(marker, prefix, sizeof(prefix) - 1);
    memcpy(marker + sizeof(prefix) - 1, nonce, 64);
    if (!argv[2][0] || strspn(argv[2], "0123456789") != strlen(argv[2]))
        return 2;
    errno = 0;
    expected_base = strtoull(argv[2], &end, 10);
    if (errno || *end)
        return 2;

    fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) { perror("read-only open"); return 5; }
    if (fstat(fd, &st) < 0 || (!S_ISBLK(st.st_mode) && !S_ISCHR(st.st_mode)) ||
        !describe(fd, &base, &length) || length != PROBE_LENGTH) {
        fprintf(stderr, "%s read-only geometry refused\n", path);
        close(fd);
        return 5;
    }
    if (base != expected_base) {
        fprintf(stderr, "%s read-only base mismatch: observed=%" PRIu64 " expected=%" PRIu64 "\n",
                path, base, expected_base);
        if (close(fd) < 0) { perror("read-only close"); return 5; }
        return 3;
    }
    result = scout_match_content(length, strcmp(expect, "tail") ? NULL : marker, read_at, &fd);
    saved = errno;
    if (!describe(fd, &after_base, &after_length) || after_base != base || after_length != length) {
        fprintf(stderr, "%s read-only geometry changed\n", path);
        close(fd);
        return 5;
    }
    if (close(fd) < 0) { perror("read-only close"); return 5; }
    if (result < 0) { errno = saved; perror("read-only scan"); return 5; }
    if (!result) { fprintf(stderr, "%s read-only content mismatch (%s)\n", path, expect); return 4; }
    printf("read-only matched %s base=%" PRIu64 " length=%" PRIu64 " logical=512 physical=512 pattern=%s\n",
           path, base, length, expect);
    return 0;
}
