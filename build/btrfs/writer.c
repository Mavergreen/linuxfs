#include "writer.h"
#include <errno.h>
#include <string.h>

static unsigned char buffer[131072] __attribute__((aligned(4096)));
static unsigned char expected[sizeof buffer] __attribute__((aligned(4096)));

static int read_exact(const struct slice_io *io, off_t offset, size_t n)
{
    ssize_t got;
    do {
        got = io->read(io->context,buffer,n,offset);
    } while (got == -1 && errno == EINTR && io->check(io->context));
    return got == (ssize_t)n;
}

static int transfer(void *context, off_t pos, const void *data, size_t n)
{
    const struct slice_io *io = context;
    if (!io->check(io->context)) return -1;
    if (!data) return pos || n || io->flush(io->context);
    if (pos < 0 || pos % 512 || !n || n % 512 || n > sizeof buffer ||
        (uint64_t)pos >= io->length || n > io->length-(uint64_t)pos) return -1;
    memcpy(buffer,data,n);
    return io->write(io->context,buffer,n,pos) != (ssize_t)n;
}

static int scan(const struct slice_io *io, int formatted)
{
    if (!io->check(io->context)) return -1;
    for (uint64_t offset = 0; offset < io->length;) {
        size_t n = io->length-offset;
        if (n > sizeof buffer) n = sizeof buffer;
        if (formatted && btrfs_expected(offset,expected,n)) return -1;
        if (!read_exact(io,offset,n) || memcmp(buffer,expected,n)) return -1;
        offset += n;
    }
    return io->check(io->context) ? 0 : -1;
}

int btrfs_write_blank(const struct slice_io *io, const char *label)
{
    if (!io || !io->check || !io->read || !io->write || !io->flush ||
        btrfs_build(io->length,label)) return -1;
    memset(expected,0,sizeof expected);
    if (scan(io,0) || btrfs_emit(transfer,(void *)io)) return -1;
    return scan(io,1);
}
