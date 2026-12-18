#include "writer.h"
#include <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <stdlib.h>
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

/* One SHA-256 per 128 KiB, at most 16 MiB for the supported range. */
typedef unsigned char digest[CC_SHA256_DIGEST_LENGTH];
struct snapshot {
    const struct slice_io *io;
    digest *hash;
};

static int stable(void *context)
{
    const struct slice_io *io = ((struct snapshot *)context)->io;
    return io->check(io->context);
}

static int matches(const struct snapshot *snapshot, uint64_t base, size_t n)
{
    digest actual;
    return CC_SHA256(buffer,(CC_LONG)n,actual) &&
        !memcmp(actual,snapshot->hash[base/sizeof buffer],sizeof actual);
}

/* Bind even short metadata reads to the complete preflight scan. */
static ssize_t verified_read(void *context, void *dst, size_t n, off_t pos)
{
    struct snapshot *snapshot = context;
    const struct slice_io *io = snapshot->io;
    if (pos<0 || (uint64_t)pos>=io->length || n>io->length-(uint64_t)pos) return -1;
    size_t done=0;
    while (done<n) {
        uint64_t offset=(uint64_t)pos+done;
        size_t skip=offset%sizeof buffer;
        uint64_t base=offset-skip;
        size_t count=io->length-base;
        if (count>sizeof buffer) count=sizeof buffer;
        if (!read_exact(io,base,count) || !matches(snapshot,base,count)) {
            errno=EIO;
            return -1;
        }
        size_t take=count-skip;
        if (take>n-done) take=n-done;
        memcpy((unsigned char *)dst+done,buffer+skip,take);
        done+=take;
    }
    return (ssize_t)n;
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

enum phase { INSPECT, CLEAR, BLANK, VERIFY };

static int scan(const struct snapshot *snapshot, enum phase phase)
{
    const struct slice_io *io=snapshot->io;
    if (!io->check(io->context)) return -1;
    int nonzero = 0;
    for (uint64_t offset = 0; offset < io->length;) {
        size_t n = io->length-offset;
        if (n > sizeof buffer) n = sizeof buffer;
        if (phase == VERIFY && btrfs_expected(offset,expected,n)) return -1;
        if (!read_exact(io,offset,n)) return -1;
        if (phase == INSPECT && !CC_SHA256(buffer,(CC_LONG)n,
                snapshot->hash[offset/sizeof buffer])) return -1;
        if (phase == CLEAR && !matches(snapshot,offset,n)) return -1;
        if (memcmp(buffer,expected,n)) {
            if (phase == CLEAR) {
                if (transfer((void *)io,offset,expected,n)) return -1;
            } else if (phase == INSPECT) nonzero = 1;
            else return -1;
        }
        offset += n;
    }
    return io->check(io->context) ? nonzero : -1;
}

static int apply(struct snapshot *snapshot)
{
    const struct slice_io *io=snapshot->io;
    struct slice_io source={snapshot,io->length,stable,verified_read,NULL,NULL};
    memset(expected,0,sizeof expected);
    int content=scan(snapshot,INSPECT);
    if (content<0) return -1;
    if (content && (!btrfs_single_source(&source) || scan(snapshot,CLEAR) ||
        transfer((void *)io,0,NULL,0) || scan(snapshot,BLANK))) return -1;
    if (btrfs_emit(transfer,(void *)io)) return -1;
    return scan(snapshot,VERIFY);
}

int btrfs_erase(const struct slice_io *io, const char *label)
{
    if (!io || !io->check || !io->read || !io->write || !io->flush ||
        btrfs_build(io->length,label)) return -1;
    size_t count=(io->length+sizeof buffer-1)/sizeof buffer;
    struct snapshot snapshot={io,calloc(count,sizeof(digest))};
    if (!snapshot.hash) return -1;
    int result=apply(&snapshot);
    free(snapshot.hash);
    return result;
}
