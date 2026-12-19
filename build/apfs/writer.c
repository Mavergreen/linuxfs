/* Wipe stale filesystem signatures, replay the APFS container journal, and
 * verify only the emitted metadata blocks on the caller's held descriptor. */
#include "writer.h"
#include "wipe.h"
#include <errno.h>
#include <stdlib.h>
#include <string.h>

enum { BLOCK = 4096 };
static unsigned char actual[BLOCK] __attribute__((aligned(BLOCK)));
static unsigned char expected[BLOCK] __attribute__((aligned(BLOCK)));

static int valid_block_size(uint32_t block_size)
{
    return block_size >= 512 && block_size <= 4096 &&
        (block_size & (block_size - 1)) == 0;
}

static int compare_u64(const void *a, const void *b)
{
    uint64_t x = *(const uint64_t *)a;
    uint64_t y = *(const uint64_t *)b;
    return (x > y) - (x < y);
}

static int verify_written(const struct slice_io *io, uint64_t *offsets, size_t count)
{
    if (!count) return -1;
    qsort(offsets, count, sizeof offsets[0], compare_u64);
    for (size_t i = 0; i < count; ++i) {
        if (i && offsets[i] == offsets[i - 1]) continue;
        if (!io->check(io->context)) return -1;
        if (apfs_expected(offsets[i], expected, BLOCK)) return -1;
        ssize_t got;
        do {
            got = io->read(io->context, actual, BLOCK, (off_t)offsets[i]);
        } while (got == -1 && errno == EINTR && io->check(io->context));
        if (got != BLOCK || memcmp(actual, expected, BLOCK)) return -1;
    }
    return io->check(io->context) ? 0 : -1;
}

struct replay {
    const struct slice_io *io;
    unsigned barriers, blocks;
    int primary;
    uint64_t *offsets;
    size_t cap;
};

static int reserve_offset(struct replay *r)
{
    if (r->blocks < r->cap) return 0;
    size_t next = r->cap ? r->cap * 2 : 64;
    if (next <= r->cap || next > SIZE_MAX / sizeof r->offsets[0]) return -1;
    uint64_t *grown = realloc(r->offsets, next * sizeof r->offsets[0]);
    if (!grown) return -1;
    r->offsets = grown;
    r->cap = next;
    return 0;
}

static int transfer(void *context, off_t pos, const void *data, size_t n)
{
    struct replay *r = context;
    const struct slice_io *io = r->io;
    if (r->barriers >= 2 || !io->check(io->context)) return -1;
    if (!data) {
        if (pos || n || !r->blocks || (r->barriers && !r->primary) ||
            io->flush(io->context)) return -1;
        ++r->barriers;
        return 0;
    }
    if (r->primary || pos < 0 || pos % BLOCK || n != BLOCK ||
        (uint64_t)pos >= io->length || n > io->length - (uint64_t)pos ||
        (!pos) != (r->barriers == 1)) return -1;
    if (reserve_offset(r)) return -1;
    memcpy(actual, data, n);
    if (io->write(io->context, actual, n, pos) != (ssize_t)n) return -1;
    r->offsets[r->blocks++] = (uint64_t)pos;
    if (!pos) r->primary = 1;
    return 0;
}

int apfs_erase(const struct slice_io *io, const char *label)
{
    if (!io || !io->check || !io->read || !io->write || !io->flush ||
        !valid_block_size(io->block_size) ||
        io->length < io->block_size || (io->length % io->block_size) ||
        apfs_build(io->length, label)) return -1;
    const struct wipe_io wipe = {
        io->context, io->length, io->block_size,
        io->check, io->write, io->flush
    };
    if (media_wipe_signatures(&wipe)) return -1;
    struct replay r = {.io = io};
    int rc = -1;
    if (!apfs_emit(transfer, &r) && r.barriers == 2 && r.primary && r.blocks)
        rc = verify_written(io, r.offsets, r.blocks);
    free(r.offsets);
    return rc;
}
