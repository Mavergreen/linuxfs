#include "format.h"
#include "shadow/capacity.h"
#include "shadow/shadow.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* One invocation per newfs process. Keep the exact ordering of mkfs writes
 * and barriers, including temporary superblocks and overlapping updates. */
enum { MAX_OPS = 65536, MAX_IO = 16384 };
#define BTRFS_SB2_OFFSET 274877906944ULL
#define BTRFS_SB2_MIN_SIZE (BTRFS_SB2_OFFSET + 4096ULL)

static struct operation {
    off_t offset;
    size_t size;
    unsigned char *data;
} *ops;
static size_t used, cap;
static uint64_t capacity;
static char volume[256];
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

static int valid_label(const char *label, size_t max_bytes)
{
    const unsigned char *p = (const unsigned char *)label;
    size_t len = 0;

    if (!p || !*p) return 0;
    while (*p) {
        unsigned char c = *p;
        size_t seq;
        if (c < 0x80) {
            if (c < 0x20 || c == 0x7f || c == '/' || c == ':') return 0;
            seq = 1;
        } else if (c >= 0xc2 && c <= 0xdf) {
            if ((p[1] & 0xc0) != 0x80) return 0;
            seq = 2;
        } else if (c >= 0xe0 && c <= 0xef) {
            unsigned char c1 = p[1], c2 = p[2];
            if ((c1 & 0xc0) != 0x80 || (c2 & 0xc0) != 0x80) return 0;
            if ((c == 0xe0 && c1 < 0xa0) || (c == 0xed && c1 > 0x9f)) return 0;
            seq = 3;
        } else if (c >= 0xf0 && c <= 0xf4) {
            unsigned char c1 = p[1], c2 = p[2], c3 = p[3];
            if ((c1 & 0xc0) != 0x80 || (c2 & 0xc0) != 0x80 || (c3 & 0xc0) != 0x80) return 0;
            if ((c == 0xf0 && c1 < 0x90) || (c == 0xf4 && c1 > 0x8f)) return 0;
            seq = 4;
        } else {
            return 0;
        }
        if (seq > max_bytes - len) return 0;
        p += seq;
        len += seq;
    }
    return len > 0;
}

static int reserve_op(void)
{
    if (used >= MAX_OPS) return 0;
    if (used < cap) return 1;
    size_t next = cap ? cap * 2 : 128;
    if (next > MAX_OPS) next = MAX_OPS;
    if (next <= cap || next > SIZE_MAX / sizeof ops[0]) return 0;
    struct operation *grown = realloc(ops, next * sizeof ops[0]);
    if (!grown) return 0;
    ops = grown;
    cap = next;
    return 1;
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
    if (!valid(fd, buf, n, pos) || !reserve_op()) return reject();
    unsigned char *copy = malloc(n);
    if (!copy) return reject();
    memcpy(copy, buf, n);
    ops[used++] = (struct operation){pos, n, copy};
    ++writes;
    return (ssize_t)n;
}

ssize_t scout_pread(int fd, void *buf, size_t n, off_t pos)
{
    if (!valid(fd, buf, n, pos)) return reject();
    ++reads;
    return btrfs_expected(pos, buf, n) ? reject() : (ssize_t)n;
}

int btrfs_expected(off_t pos, void *buf, size_t n)
{
    if ((!active && !emitted) || failed || !buf || !n || pos < 0 ||
        (uint64_t)pos >= capacity || n > capacity - (uint64_t)pos) return -1;
    memset(buf, 0, n);
    for (size_t i = 0; i < used; ++i) {
        const struct operation *op = &ops[i];
        off_t start = op->offset > pos ? op->offset : pos;
        off_t end = op->offset + (off_t)op->size;
        if (end > pos + (off_t)n) end = pos + (off_t)n;
        if (start < end)
            memcpy((unsigned char *)buf + (start - pos),
                   op->data + (start - op->offset), (size_t)(end - start));
    }
    return 0;
}

int scout_fsync(int fd)
{
    if (btrfs_scout_check_image(fd) || !reserve_op()) return reject();
    ops[used++] = (struct operation){0, 0, NULL};
    ++flushes;
    return 0;
}

static int valid_sb_op(const struct operation *op, off_t expected_off)
{
    return op->size == 4096 && op->offset == expected_off &&
        !memcmp(op->data + 64, "_BHRfS_M", 8) &&
        !memcmp(op->data + 299, volume, strlen(volume) + 1);
}

/* The measured single-device finalization sequence has a barrier before
 * each primary superblock write, a barrier after the primary, backup superblock
 * writes (64 MiB and, above 256 GiB, 256 GiB), and two trailing barriers
 * including our own. */
static int finalized(void)
{
    int has_sb2 = capacity >= BTRFS_SB2_MIN_SIZE;
    size_t tail = has_sb2 ? 7 : 6;
    if (used < tail) return 0;
    const struct operation *end = ops + used - tail;
    if (!has_sb2) {
        if (end[0].size || end[2].size || end[4].size || end[5].size) return 0;
        return valid_sb_op(&end[1], 65536) && valid_sb_op(&end[3], 67108864);
    }
    if (end[0].size || end[2].size || end[5].size || end[6].size) return 0;
    return valid_sb_op(&end[1], 65536) && valid_sb_op(&end[3], 67108864) &&
        valid_sb_op(&end[4], (off_t)BTRFS_SB2_OFFSET);
}

int btrfs_build(uint64_t bytes, const char *label)
{
    if (capacity || failed || bytes < 268394496 || bytes > (uint64_t)INT64_MAX ||
        bytes % 4096 || !valid_label(label, sizeof volume - 1))
        return reject();
    strcpy(volume, label);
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
        fcntl(tree, F_GETFD) != -1 || errno != EBADF || scout_fsync(owner)))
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
        if (output(context, op->offset, op->data, op->size) || failed) return reject();
    }
    emitted = 1;
    return 0;
}
