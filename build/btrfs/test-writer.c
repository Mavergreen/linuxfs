/* A new process per formatter invocation, memory-only slice. */
#include "writer.h"
#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

enum { SIZE = 268394496 };
enum fault {
    NONE, INTERRUPT_READ, STALE, LAST_BYTE, SHORT_READ, BAD_READ,
    LOST_BEFORE_WRITE, LOST_AFTER_WRITE, PARTIAL, INTERRUPT_WRITE,
    FAILED_FLUSH, READBACK, LOST_AFTER_VERIFY, INVALID_SIZE, INVALID_LABEL,
    CASES
};
static struct {
    enum fault fault;
    unsigned writes, flushes, checks;
    uint64_t seen;
    unsigned char *bytes;
} sim;

static int check(void *ctx)
{
    assert(ctx == &sim);
    ++sim.checks;
    if (sim.fault == STALE) return 0;
    if (sim.fault == LOST_BEFORE_WRITE && sim.seen == SIZE) return 0;
    if (sim.fault == LOST_AFTER_WRITE && sim.writes) return 0;
    if (sim.fault == LOST_AFTER_VERIFY && sim.seen == SIZE*2) return 0;
    return 1;
}

static void bounded(void *ctx, const void *buf, size_t n, off_t pos)
{
    assert(ctx == &sim && buf && !((uintptr_t)buf%4096));
    assert(n && n%512==0 && pos>=0 && pos%512==0 && pos<SIZE && n<=(size_t)(SIZE-pos));
}

static ssize_t read_at(void *ctx, void *buf, size_t n, off_t pos)
{
    bounded(ctx,buf,n,pos);
    if (sim.fault == LAST_BYTE && sim.seen>=SIZE) {
        memcpy(buf,sim.bytes+pos,n);
        return n;
    }
    assert(sim.seen%SIZE==(uint64_t)pos);
    if (sim.fault == INTERRUPT_READ && sim.checks==1) {
        errno=EINTR;
        return -1;
    }
    if (sim.fault == BAD_READ) { errno=EIO; return -1; }
    if (sim.fault == SHORT_READ && pos+(off_t)n==SIZE) return n-512;
    memcpy(buf,sim.bytes+pos,n);
    sim.seen+=n;
    if (sim.fault == READBACK && sim.seen==SIZE*2) ((char *)buf)[n-1]^=1;
    return n;
}

static ssize_t write_at(void *ctx, const void *buf, size_t n, off_t pos)
{
    bounded(ctx,buf,n,pos);
    assert(sim.seen==SIZE);
    ++sim.writes;
    if (sim.fault == PARTIAL) return n-512;
    if (sim.fault == INTERRUPT_WRITE) { errno=EINTR; return -1; }
    memcpy(sim.bytes+pos,buf,n);
    return n;
}

static int flush(void *ctx)
{
    assert(ctx == &sim && sim.seen==SIZE);
    ++sim.flushes;
    return sim.fault==FAILED_FLUSH ? -1 : 0;
}

static void run(enum fault fault)
{
    sim.fault=fault;
    sim.bytes=calloc(SIZE,1);
    assert(sim.bytes);
    if (fault==LAST_BYTE) sim.bytes[SIZE-1]=1;
    struct slice_io io={&sim,SIZE,check,read_at,write_at,flush};
    if (fault==INVALID_SIZE) io.length-=512;
    int rc=btrfs_erase(&io,fault==INVALID_LABEL ? "a/b" : "Test");
    switch (fault) {
    case NONE: case INTERRUPT_READ:
        assert(!rc && sim.seen==SIZE*2 && sim.writes && sim.flushes);
        assert(!memcmp(sim.bytes+65536+64,"_BHRfS_M",8));
        assert(!memcmp(sim.bytes+67108864+299,"Test",5));
        break;
    case PARTIAL: case INTERRUPT_WRITE: case LOST_AFTER_WRITE:
        assert(rc && sim.writes==1 && !sim.flushes);
        break;
    case FAILED_FLUSH:
        assert(rc && sim.flushes==1 && sim.seen==SIZE);
        break;
    case READBACK: case LOST_AFTER_VERIFY:
        assert(rc && sim.writes && sim.seen==SIZE*2);
        break;
    default:
        assert(rc && !sim.writes && !sim.flushes);
    }
}

int main(void)
{
    for (int i=0; i<CASES; ++i) {
        pid_t pid=fork();
        assert(pid>=0);
        if (!pid) { run(i); _exit(0); }
        int status;
        if (waitpid(pid,&status,0)!=pid || !WIFEXITED(status) || WEXITSTATUS(status)) {
            fprintf(stderr,"failed case %d\n",i);
            return 1;
        }
    }
    printf("%d simulated slice cases passed\n",CASES);
    return 0;
}
