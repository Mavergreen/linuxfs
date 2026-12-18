#include "format.h"
#include "shadow/capacity.h"
#include "shadow/shadow.h"
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* One invocation per newfs process. Keep the exact ordering of mkfs writes
 * and barriers, including temporary superblocks and overlapping updates. */
enum { LIMIT = 1024, MAX_IO = 16384 };
static struct operation {
    off_t offset;
    size_t size;
    unsigned char *data;
} ops[LIMIT];
static size_t used;
static uint64_t capacity;
static char volume[12];
static int owner = -1, tree = -1, active, failed, ready;
static unsigned reads, writes, flushes;
static int emitted;

int btrfs_scout_format_fd(int fd);
uint64_t scout_capacity(void) { return capacity; }
const char *scout_label(void) { return volume; }

static int reject(void)
{
    failed = 1;
    errno = EIO;
    return -1;
}

int btrfs_scout_check_image(int fd)
{
    if (!active || failed || fd < 3 || (fd != owner && fd != tree) ||
        fcntl(fd, F_GETFD) < 0) return reject();
    return 0;
}

int scout_dup(int fd)
{
    if (fd != owner || tree >= 0 || btrfs_scout_check_image(fd)) return reject();
    tree = fcntl(fd, F_DUPFD_CLOEXEC, 3);
    return tree < 0 ? reject() : tree;
}

static int valid(int fd, const void *buf, size_t n, off_t pos)
{
    return !btrfs_scout_check_image(fd) && buf && n && n <= MAX_IO &&
        !(n % 512) && pos >= 0 && !(pos % 512) &&
        (uint64_t)pos < capacity && n <= capacity - (uint64_t)pos;
}

ssize_t scout_pwrite(int fd, const void *buf, size_t n, off_t pos)
{
    if (!valid(fd,buf,n,pos) || used == LIMIT) return reject();
    unsigned char *copy = malloc(n);
    if (!copy) return reject();
    memcpy(copy,buf,n);
    ops[used++] = (struct operation){pos,n,copy};
    ++writes;
    return n;
}

ssize_t scout_pread(int fd, void *buf, size_t n, off_t pos)
{
    if (!valid(fd,buf,n,pos)) return reject();
    ++reads;
    return btrfs_expected(pos,buf,n) ? reject() : (ssize_t)n;
}

int btrfs_expected(off_t pos, void *buf, size_t n)
{
    if ((!active && !emitted) || failed || !buf || !n || pos < 0 ||
        (uint64_t)pos >= capacity || n > capacity-(uint64_t)pos) return -1;
    memset(buf,0,n);
    for (size_t i = 0; i < used; ++i) {
        const struct operation *op = &ops[i];
        off_t start = op->offset > pos ? op->offset : pos;
        off_t end = op->offset + (off_t)op->size;
        if (end > pos + (off_t)n) end = pos + (off_t)n;
        if (start < end)
            memcpy((unsigned char *)buf + (start-pos),
                   op->data + (start-op->offset), (size_t)(end-start));
    }
    return 0;
}

int scout_fsync(int fd)
{
    if (btrfs_scout_check_image(fd) || used == LIMIT) return reject();
    ops[used++] = (struct operation){0,0,NULL};
    ++flushes;
    return 0;
}

/* The measured single-device finalization sequence has a barrier before
 * each final superblock and two after the backup, including our own. */
static int finalized(void)
{
    if (used < 6) return 0;
    const struct operation *end = ops + used - 6;
    if (end[0].size || end[2].size || end[4].size || end[5].size) return 0;
    for (int i = 1; i <= 3; i += 2) {
        const struct operation *op = &end[i];
        if (op->size != 4096 || op->offset != (i == 1 ? 65536 : 67108864) ||
            memcmp(op->data+64,"_BHRfS_M",8) ||
            memcmp(op->data+299,volume,strlen(volume)+1)) return 0;
    }
    return 1;
}

int btrfs_build(uint64_t bytes, const char *label)
{
    if (capacity || failed || bytes < 268394496 || bytes > (64ULL << 30) ||
        bytes % 4096 || !label || !*label || strlen(label) >= sizeof volume)
        return reject();
    for (const unsigned char *p = (const unsigned char *)label; *p; ++p)
        if (*p < 32 || *p > 126 || *p == '/' || *p == ':') return reject();
    strcpy(volume,label);
    capacity = bytes;

    /* Use the read end of a private pipe for upstream descriptor lifetime.
     * All storage operations resolve against the in-memory image. */
    int pair[2];
    if (pipe(pair)) return reject();
    owner = pair[0];
    if (close(pair[1]) || owner < 3) {
        close(owner);
        return reject();
    }
    active = 1;
    int result = btrfs_scout_format_fd(owner);
    if (!result && (failed || !reads || !writes || !flushes || tree < 0 ||
        fcntl(tree,F_GETFD) != -1 || errno != EBADF || scout_fsync(owner)))
        result = reject();
    active = 0;
    if (close(owner) || result || !finalized()) return reject();
    ready = 1;
    return 0;
}

int btrfs_emit(btrfs_output output, void *context)
{
    if (!ready || !output || failed) return reject();
    ready = 0;
    for (size_t i = 0; i < used; ++i) {
        const struct operation *op = &ops[i];
        if (output(context,op->offset,op->data,op->size) || failed) return reject();
    }
    emitted = 1;
    return 0;
}
