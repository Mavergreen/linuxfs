/* Wipe stale filesystem signatures, replay the Btrfs operation stream, and
 * verify only the emitted metadata ranges on the caller's held descriptor. */
#include "writer.h"
#include "wipe.h"
#include <errno.h>
#include <stdlib.h>
#include <string.h>

static unsigned char buffer[131072] __attribute__((aligned(4096)));
static unsigned char expected[sizeof buffer] __attribute__((aligned(4096)));

struct span {
    uint64_t start;
    uint64_t end;
};

static int valid_block_size(uint32_t block_size)
{
    return block_size >= 512 && block_size <= 4096 &&
        (block_size & (block_size - 1)) == 0;
}

static int compare_span(const void *a, const void *b)
{
    const struct span *x = a;
    const struct span *y = b;
    if (x->start != y->start) return (x->start > y->start) - (x->start < y->start);
    return (x->end > y->end) - (x->end < y->end);
}

static int read_exact(const struct slice_io *io, off_t offset, size_t n)
{
    ssize_t got;
    do {
        got = io->read(io->context, buffer, n, offset);
    } while (got == -1 && errno == EINTR && io->check(io->context));
    return got == (ssize_t)n;
}

static int verify_written(const struct slice_io *io, struct span *ranges, size_t count)
{
    if (!count) return -1;
    qsort(ranges, count, sizeof ranges[0], compare_span);
    size_t merged = 0;
    for (size_t i = 1; i < count; ++i) {
        if (ranges[i].start <= ranges[merged].end) {
            if (ranges[i].end > ranges[merged].end)
                ranges[merged].end = ranges[i].end;
        } else {
            ranges[++merged] = ranges[i];
        }
    }
    ++merged;
    for (size_t i = 0; i < merged; ++i) {
        uint64_t pos = ranges[i].start;
        while (pos < ranges[i].end) {
            uint64_t rem = ranges[i].end - pos;
            size_t chunk = rem > sizeof buffer ? sizeof buffer : (size_t)rem;
            if (!io->check(io->context)) return -1;
            if (btrfs_expected((off_t)pos, expected, chunk)) return -1;
            if (!read_exact(io, (off_t)pos, chunk)) return -1;
            if (memcmp(buffer, expected, chunk)) return -1;
            pos += chunk;
        }
    }
    return io->check(io->context) ? 0 : -1;
}

struct replay {
    const struct slice_io *io;
    struct span *ranges;
    size_t count, cap, writes, flushes;
    int last_was_flush;
};

static int reserve_range(struct replay *r)
{
    if (r->count < r->cap) return 0;
    size_t next = r->cap ? r->cap * 2 : 64;
    if (next <= r->cap || next > SIZE_MAX / sizeof r->ranges[0]) return -1;
    struct span *grown = realloc(r->ranges, next * sizeof r->ranges[0]);
    if (!grown) return -1;
    r->ranges = grown;
    r->cap = next;
    return 0;
}

static int transfer(void *context, off_t pos, const void *data, size_t n)
{
    struct replay *r = context;
    const struct slice_io *io = r->io;
    uint32_t align = io->block_size;
    if (!io->check(io->context)) return -1;
    if (!data) {
        if (pos || n || io->flush(io->context)) return -1;
        ++r->flushes;
        r->last_was_flush = 1;
        return 0;
    }
    if (pos < 0 || (uint64_t)pos % align || !n || n % align || n > sizeof buffer ||
        (uint64_t)pos >= io->length || n > io->length - (uint64_t)pos) return -1;
    if (reserve_range(r)) return -1;
    memcpy(buffer, data, n);
    if (io->write(io->context, buffer, n, pos) != (ssize_t)n) return -1;
    r->ranges[r->count++] = (struct span){(uint64_t)pos, (uint64_t)pos + n};
    ++r->writes;
    r->last_was_flush = 0;
    return 0;
}

/* Btrfs uses whole 4 KiB sectors. A 10.9.5 MBR slice need not be a 4 KiB
 * multiple (671087616 bytes on a 640 MiB disk, Mavericks run 50494595041), so
 * the filesystem ends at the last whole sector; the wipe still covers the slice
 * to its last byte. */
int btrfs_erase(const struct slice_io *io, const char *label)
{
    if (!io || !io->check || !io->read || !io->write || !io->flush ||
        !valid_block_size(io->block_size) ||
        io->length < io->block_size || (io->length % io->block_size) ||
        btrfs_build(io->length & ~(uint64_t)4095, label)) return -1;
    const struct wipe_io wipe = {
        io->context, io->length, io->block_size,
        io->check, io->write, io->flush
    };
    if (media_wipe_signatures(&wipe)) return -1;
    struct replay r = {.io = io};
    int rc = -1;
    if (!btrfs_emit(transfer, &r) && r.writes && r.flushes && r.last_was_flush)
        rc = verify_written(io, r.ranges, r.count);
    free(r.ranges);
    return rc;
}
