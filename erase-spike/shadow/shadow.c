/* One process, one blank slice, one memory image. No disk output mode. */
#include <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "../media-darwin.h"
#include "shadow.h"

enum { LENGTH = 256 * 1024 * 1024, PAGE_BYTES = 4096 };
static unsigned char *image;
static int owner = -1, copy = -1, failed, active, complete;
static unsigned reads, writes, flushes;
static const struct dry_fixture *fixture;
static int (*validate)(const struct dry_fixture *, int);
static int (*check_copy)(const struct dry_fixture *, int);
int btrfs_scout_format_fd(int);

static int reject(void)
{
    failed = 1;
    errno = EIO;
    return -1;
}

int btrfs_scout_check_image(int fd)
{
    if (!active || failed || fd < 0 || (fd != owner && fd != copy)) return reject();
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0 || (flags & (O_ACCMODE | O_APPEND)) != O_RDWR ||
        validate(fixture, fd)) return reject();
    return 0;
}

int scout_dup(int fd)
{
    if (fd != owner || copy >= 0 || btrfs_scout_check_image(fd)) return reject();
    copy = fcntl(fd, F_DUPFD_CLOEXEC, 3);
    if (copy < 0) return reject();
    int flags = fcntl(copy, F_GETFD);
    if (flags < 0 || !(flags & FD_CLOEXEC) || btrfs_scout_check_image(copy) ||
        check_copy(fixture, copy)) {
        close(copy);
        return reject();
    }
    printf("held owner=%d duplicate=%d CLOEXEC verified\n", fd, copy);
    return copy;
}

static int transfer(int fd, const void *buf, size_t n, off_t pos)
{
    if (!buf || !n || n % 512 || pos < 0 || pos % 512 || pos >= LENGTH ||
        n > (size_t)(LENGTH - pos)) return reject();
    return btrfs_scout_check_image(fd);
}

ssize_t scout_pread(int fd, void *buf, size_t n, off_t pos)
{
    if (transfer(fd, buf, n, pos)) return -1;
    memcpy(buf, image + pos, n);
    reads++;
    return n;
}

ssize_t scout_pwrite(int fd, const void *buf, size_t n, off_t pos)
{
    if (transfer(fd, buf, n, pos)) return -1;
    memcpy(image + pos, buf, n);
    writes++;
    return n;
}

int scout_fsync(int fd)
{
    if (btrfs_scout_check_image(fd)) return -1;
    flushes++;
    return 0;
}

int shadow_format(const struct dry_fixture *f, int fd,
                  int (*check)(const struct dry_fixture *, int),
                  int (*duplicate)(const struct dry_fixture *, int))
{
    if (image || fd < 3 || f->length != LENGTH || !(image = calloc(1, LENGTH))) return reject();
    fixture = f;
    owner = fd;
    validate = check;
    check_copy = duplicate;
    active = 1;
    int result = btrfs_scout_format_fd(fd);
    if (!result && (failed || !reads || !writes || !flushes || copy < 0 ||
        fcntl(copy, F_GETFD) != -1 || errno != EBADF || scout_fsync(owner)))
        result = reject();
    active = 0;
    printf("memory mkfs result=%d reads=%u writes=%u flushes=%u\n", result, reads, writes, flushes);
    if (result) return reject();
    printf("closed duplicate=%d rechecking owner=%d\n", copy, fd);
    complete = 1;
    return 0;
}

static void hex(const unsigned char *p, unsigned n)
{
    static const char digits[] = "0123456789abcdef";
    for (unsigned i = 0; i < n; i++) {
        putchar(digits[p[i] >> 4]);
        putchar(digits[p[i] & 15]);
    }
    putchar('\n');
}

int shadow_export(void)
{
    static const unsigned char zero[PAGE_BYTES];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    if (!complete || failed || !CC_SHA256(image, LENGTH, digest)) return -1;
    complete = 0;
    for (unsigned i = 0; i < LENGTH; i += PAGE_BYTES) {
        if (!memcmp(image + i, zero, PAGE_BYTES)) continue;
        printf("SHADOW %u ", i);
        hex(image + i, PAGE_BYTES);
    }
    printf("SHADOW sha256 ");
    hex(digest, sizeof digest);
    return fflush(stdout) || ferror(stdout) ? -1 : 0;
}
