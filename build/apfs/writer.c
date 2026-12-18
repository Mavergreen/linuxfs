/* Only an all-zero slice may receive a new container. Keep all reads,
 * writes and barriers on the caller's exclusive descriptor. */
#include "writer.h"
#include <errno.h>
#include <string.h>

enum { BLOCK = 4096, WINDOW = 131072 };
static unsigned char actual[WINDOW] __attribute__((aligned(BLOCK)));
static unsigned char expected[WINDOW] __attribute__((aligned(BLOCK)));

static int scan(const struct slice_io *io, int verify)
{
    if (!io->check(io->context)) return -1;
    if (!verify) memset(expected,0,sizeof expected);
    for (uint64_t offset=0; offset<io->length;) {
        size_t n=io->length-offset;
        if (n>WINDOW) n=WINDOW;
        if (verify && apfs_expected(offset,expected,n)) return -1;
        ssize_t got;
        do {
            got=io->read(io->context,actual,n,offset);
        } while (got==-1 && errno==EINTR && io->check(io->context));
        if (got!=(ssize_t)n) return -1;
        if (memcmp(actual,expected,n)) return verify ? -1 : APFS_NOT_BLANK;
        offset+=n;
    }
    return io->check(io->context) ? 0 : -1;
}

struct replay {
    const struct slice_io *io;
    unsigned barriers, blocks;
    int primary;
};

static int transfer(void *context, off_t pos, const void *data, size_t n)
{
    struct replay *r=context;
    const struct slice_io *io=r->io;
    if (r->barriers>=2 || !io->check(io->context)) return -1;
    if (!data) {
        if (pos || n || !r->blocks || (r->barriers && !r->primary) ||
            io->flush(io->context)) return -1;
        ++r->barriers;
        return 0;
    }
    if (r->primary || pos<0 || pos%BLOCK || n!=BLOCK ||
        (uint64_t)pos>=io->length || n>io->length-(uint64_t)pos ||
        (!pos)!=(r->barriers==1)) return -1;
    memcpy(actual,data,n);
    if (io->write(io->context,actual,n,pos)!=(ssize_t)n) return -1;
    ++r->blocks;
    if (!pos) r->primary=1;
    return 0;
}

int apfs_erase(const struct slice_io *io, const char *label)
{
    if (!io || !io->check || !io->read || !io->write || !io->flush ||
        apfs_build(io->length,label)) return -1;
    int status=scan(io,0);
    if (status) return status;
    struct replay r={.io=io};
    if (apfs_emit(transfer,&r) || r.barriers!=2 || !r.primary) return -1;
    return scan(io,1);
}
