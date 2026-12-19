/* A new process per formatter invocation, memory-only slice. */
#include "writer.h"
#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

enum { SIZE = 268394496, TAIL = 3072, CAP = SIZE + 4096, MAX_WRITTEN = 4096 };
enum fault {
    NONE, INTERRUPT_READ, STALE, LAST_BYTE, DIRTY, UTF8_LABEL,
    SHORT_READ, BAD_READ, LOST_BEFORE_WRITE, LOST_AFTER_WRITE, PARTIAL,
    INTERRUPT_WRITE, FAILED_FLUSH, READBACK, LOST_AFTER_VERIFY,
    INVALID_SIZE, INVALID_LABEL, SECTOR_512, WIPE_FLUSH_FAIL, UNALIGNED_TAIL, CASES
};
struct span {
    uint64_t start, end;
};
static struct {
    enum fault fault;
    uint32_t block_size;
    uint64_t length;
    unsigned writes, flushes, checks, reads, verify_reads;
    int wipe_done;
    uint64_t read_bytes;
    uint64_t unique_written;
    struct span emitted[MAX_WRITTEN];
    unsigned emitted_count;
    unsigned char *bytes;
} sim;

static void record_emitted(uint64_t start, uint64_t end)
{
    assert(sim.emitted_count < MAX_WRITTEN);
    sim.emitted[sim.emitted_count++] = (struct span){start, end};
}

static uint64_t compute_unique_written(void)
{
    struct span copy[MAX_WRITTEN];
    unsigned n = sim.emitted_count;
    if (!n) return 0;
    memcpy(copy, sim.emitted, n * sizeof copy[0]);
    for (unsigned i = 1; i < n; ++i) {
        struct span key = copy[i];
        unsigned j = i;
        while (j > 0 && (copy[j-1].start > key.start ||
               (copy[j-1].start == key.start && copy[j-1].end > key.end))) {
            copy[j] = copy[j-1];
            --j;
        }
        copy[j] = key;
    }
    uint64_t total = 0, cur_s = copy[0].start, cur_e = copy[0].end;
    for (unsigned i = 1; i < n; ++i) {
        if (copy[i].start <= cur_e) {
            if (copy[i].end > cur_e) cur_e = copy[i].end;
        } else {
            total += cur_e - cur_s;
            cur_s = copy[i].start;
            cur_e = copy[i].end;
        }
    }
    return total + (cur_e - cur_s);
}

static int check(void *ctx)
{
    assert(ctx == &sim);
    ++sim.checks;
    if (sim.fault == STALE) return 0;
    if (sim.fault == LOST_BEFORE_WRITE && sim.wipe_done) return 0;
    if (sim.fault == LOST_AFTER_WRITE && sim.writes && sim.wipe_done) return 0;
    if (sim.fault == LOST_AFTER_VERIFY && sim.unique_written &&
        sim.read_bytes == sim.unique_written) return 0;
    return 1;
}

static void bounded(void *ctx, const void *buf, size_t n, off_t pos)
{
    assert(ctx == &sim && buf && !((uintptr_t)buf%4096));
    assert(n && n%sim.block_size==0 && pos>=0 && pos%sim.block_size==0 &&
           (uint64_t)pos<sim.length && n<=sim.length-(uint64_t)pos);
}

static ssize_t read_at(void *ctx, void *buf, size_t n, off_t pos)
{
    bounded(ctx,buf,n,pos);
    ++sim.reads;
    if (sim.wipe_done) ++sim.verify_reads;
    if (sim.fault == INTERRUPT_READ && sim.verify_reads == 1) {
        errno=EINTR;
        return -1;
    }
    if (sim.fault == BAD_READ) { errno=EIO; return -1; }
    if (sim.fault == SHORT_READ && sim.verify_reads == 1) return (ssize_t)n - 512;
    memcpy(buf,sim.bytes+pos,n);
    sim.read_bytes += n;
    if (sim.fault == READBACK && sim.verify_reads == 1) ((char *)buf)[n-1]^=1;
    return (ssize_t)n;
}

static ssize_t write_at(void *ctx, const void *buf, size_t n, off_t pos)
{
    bounded(ctx,buf,n,pos);
    if (!sim.wipe_done) {
        for (size_t i = 0; i < n; ++i) assert(((const unsigned char *)buf)[i] == 0);
        memcpy(sim.bytes+pos,buf,n);
        return (ssize_t)n;
    }
    ++sim.writes;
    if (sim.fault == PARTIAL) return (ssize_t)n - 512;
    if (sim.fault == INTERRUPT_WRITE) { errno=EINTR; return -1; }
    record_emitted((uint64_t)pos, (uint64_t)pos + n);
    sim.unique_written = compute_unique_written();
    memcpy(sim.bytes+pos,buf,n);
    return (ssize_t)n;
}

static int flush(void *ctx)
{
    assert(ctx == &sim);
    if (!sim.wipe_done) {
        for (size_t i = 0; i < 4096; ++i) {
            assert(sim.bytes[65536 + i] == 0);
            assert(sim.bytes[67108864 + i] == 0);
        }
        sim.wipe_done = 1;
        ++sim.flushes;
        return sim.fault == WIPE_FLUSH_FAIL ? -1 : 0;
    }
    ++sim.flushes;
    return sim.fault==FAILED_FLUSH ? -1 : 0;
}

static void plant_dirty_signatures(void)
{
    sim.bytes[510] = 0x55;
    sim.bytes[511] = 0xaa;
    memcpy(sim.bytes + 82, "FAT32   ", 8);
    memcpy(sim.bytes + 1024, "H+", 2);
    sim.bytes[1024 + 0x38] = 0x53;
    sim.bytes[1024 + 0x39] = 0xef;
    memcpy(sim.bytes + 65536 + 64, "_BHRfS_M", 8);
    memcpy(sim.bytes + 67108864 + 64, "_BHRfS_M", 8);
    memcpy(sim.bytes + SIZE - 1024, "H+", 2);
    memcpy(sim.bytes + SIZE - 512, "EFI PART", 8);
    sim.bytes[(128U << 20) + 12345] = 0xa5;
}

static void run(enum fault fault)
{
    sim.fault=fault;
    sim.block_size=(fault==SECTOR_512 || fault==UNALIGNED_TAIL) ? 512 : 4096;
    /* UNALIGNED_TAIL: 671087616 % 4096, the measured 10.9.5 MBR slice's overhang */
    sim.length=(fault==UNALIGNED_TAIL) ? SIZE + TAIL : SIZE;
    sim.bytes=calloc(CAP,1);
    assert(sim.bytes);
    if (fault==LAST_BYTE) sim.bytes[SIZE-1]=1;
    if (fault==DIRTY) plant_dirty_signatures();
    if (fault==UNALIGNED_TAIL) memcpy(sim.bytes + sim.length - 512, "EFI PART", 8);
    const char *label = fault==INVALID_LABEL ? "a/b" :
                        fault==UTF8_LABEL ? "Caf\xc3\xa9" :
                        fault==DIRTY ? "My Backup Drive" : "Test";
    struct slice_io io={&sim,sim.length,sim.block_size,check,read_at,write_at,flush};
    if (fault==INVALID_SIZE) io.length-=512;
    int rc=btrfs_erase(&io,label);
    switch (fault) {
    case NONE: case INTERRUPT_READ: case LAST_BYTE: case DIRTY: case UTF8_LABEL:
    case SECTOR_512: case UNALIGNED_TAIL:
        assert(!rc && sim.writes && sim.flushes > 1);
        assert(sim.read_bytes > 0 && sim.read_bytes < SIZE);
        assert(sim.read_bytes == sim.unique_written);
        assert(!memcmp(sim.bytes+65536+64,"_BHRfS_M",8));
        assert(!memcmp(sim.bytes+67108864+299,label,strlen(label)+1));
        if (fault==LAST_BYTE) assert(sim.bytes[SIZE-1]==0);
        if (fault==UNALIGNED_TAIL) {
            /* the filesystem ends at the last whole 4 KiB sector; the wipe reaches the slice's end */
            assert(memcmp(sim.bytes+sim.length-512,"EFI PART",8)!=0);
            for (unsigned i = 0; i < sim.emitted_count; ++i) assert(sim.emitted[i].end <= SIZE);
        }
        if (fault==DIRTY) {
            assert(sim.bytes[510]==0 && sim.bytes[511]==0);
            assert(memcmp(sim.bytes+82,"FAT32   ",8)!=0);
            assert(memcmp(sim.bytes+1024,"H+",2)!=0);
            assert(!(sim.bytes[1024+0x38]==0x53 && sim.bytes[1024+0x39]==0xef));
            assert(memcmp(sim.bytes+SIZE-1024,"H+",2)!=0);
            assert(memcmp(sim.bytes+SIZE-512,"EFI PART",8)!=0);
            assert(sim.bytes[(128U << 20) + 12345]==0xa5);
        }
        break;
    case PARTIAL: case INTERRUPT_WRITE: case LOST_AFTER_WRITE:
        assert(rc && sim.writes==1 && sim.flushes==1);
        break;
    case FAILED_FLUSH:
        assert(rc && sim.flushes==2 && sim.read_bytes==0);
        break;
    case READBACK: case SHORT_READ: case BAD_READ:
        assert(rc && sim.writes && sim.flushes > 1);
        break;
    case LOST_AFTER_VERIFY:
        assert(rc && sim.writes && sim.read_bytes==sim.unique_written);
        break;
    case LOST_BEFORE_WRITE: case WIPE_FLUSH_FAIL:
        assert(rc && !sim.writes && sim.flushes==1);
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
