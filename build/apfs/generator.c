/* Generate one single-device APFS container with one unencrypted volume.
 * Link the upstream metadata constructors without the CLI or any file I/O.
 * Each allocation is private to one journal entry until the process exits. */
#include "apfs.h"
#include <limits.h>
#include <setjmp.h>
#include <stdlib.h>
#include <string.h>
#include <uuid/uuid.h>
#include <apfs/checksum.h>
#include "mkapfs.h"
#include "super.h"

enum { BLOCK = 4096, MAX_BLOCKS = 65536 };

struct alloc_entry {
    unsigned char *buf;
    uint64_t blocks;
    int written;
};

static struct alloc_entry *allocs;
static size_t alloc_count, alloc_cap;
static uint64_t allocated;

static struct {
    uint64_t pos;
    unsigned char *data;
} *writes;
static size_t write_count, write_cap;

static struct parameters parameters;
struct parameters *param = &parameters;
int fd_tier2 = -1;

static jmp_buf failure;
static int started, generating, ready, emitted;
static uint64_t capacity;

void fatal(const char *message)
{
    (void)message;
    if (!generating) abort();
    longjmp(failure, 1);
}

void system_error(void)
{
    fatal("generator failed");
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

void *get_zeroed_blocks(u64 blocks)
{
    if (!generating || !blocks || blocks > MAX_BLOCKS - allocated ||
        blocks > SIZE_MAX / BLOCK)
        fatal("block pool exhausted");
    if (alloc_count == alloc_cap) {
        size_t next = alloc_cap ? alloc_cap * 2 : 64;
        if (next <= alloc_cap || next > SIZE_MAX / sizeof allocs[0])
            fatal("allocation table exhausted");
        struct alloc_entry *grown = realloc(allocs, next * sizeof allocs[0]);
        if (!grown) fatal("out of memory");
        allocs = grown;
        alloc_cap = next;
    }
    void *buf = NULL;
    if (posix_memalign(&buf, BLOCK, (size_t)blocks * BLOCK) || !buf)
        fatal("out of memory");
    memset(buf, 0, (size_t)blocks * BLOCK);
    allocs[alloc_count++] = (struct alloc_entry){buf, blocks, 0};
    allocated += blocks;
    return buf;
}

void apfs_writeall(void *buf, u64 blocks, u64 bno)
{
    if (!generating || !buf || !blocks ||
        bno >= capacity / BLOCK || blocks > capacity / BLOCK - bno ||
        blocks > MAX_BLOCKS - write_count)
        fatal("invalid block range");
    struct alloc_entry *entry = NULL;
    for (size_t i = 0; i < alloc_count; ++i) {
        if (allocs[i].buf == buf && !allocs[i].written && allocs[i].blocks == blocks) {
            entry = &allocs[i];
            break;
        }
    }
    if (!entry) fatal("invalid block range");
    if (write_count + blocks > write_cap) {
        size_t next = write_cap ? write_cap : 64;
        while (next < write_count + blocks) {
            if (next > SIZE_MAX / 2 / sizeof writes[0]) fatal("write table exhausted");
            next *= 2;
        }
        void *grown = realloc(writes, next * sizeof writes[0]);
        if (!grown) fatal("out of memory");
        writes = grown;
        write_cap = next;
    }
    entry->written = 1;
    for (u64 i = 0; i < blocks; ++i) {
        writes[write_count].pos = (bno + i) * BLOCK;
        writes[write_count++].data = (unsigned char *)buf + i * BLOCK;
    }
}

/* Only accept a complete journal with matching primary and checkpoint
 * containers. Block zero must appear once and be the final write. */
static int complete(const char *label, const uuid_t container, const uuid_t volume)
{
    if (write_count != allocated || write_count < 3 || writes[write_count - 1].pos ||
        writes[write_count - 2].pos != CPOINT_SB_BNO * BLOCK) return 0;
    const struct apfs_nx_superblock *nx = (void *)writes[write_count - 1].data;
    if (nx->nx_magic != APFS_NX_MAGIC || nx->nx_block_size != BLOCK ||
        nx->nx_block_count != capacity / BLOCK ||
        nx->nx_incompatible_features != APFS_NX_INCOMPAT_VERSION2 ||
        memcmp(nx->nx_uuid, container, 16) ||
        memcmp(nx, writes[write_count - 2].data, BLOCK)) return 0;
    int found = 0;
    for (size_t i = 0; i < write_count; ++i) {
        uint64_t pos = writes[i].pos;
        unsigned char *block = writes[i].data;
        if (!pos && i != write_count - 1) return 0;
        if (pos != FIRST_VOL_BNO * BLOCK && i < write_count - 2) continue;
        struct apfs_obj_phys *obj = (void *)block;
        if (obj->o_cksum != fletcher64(block + 8, BLOCK - 8)) return 0;
        if (pos == FIRST_VOL_BNO * BLOCK) {
            const struct apfs_superblock *sb = (void *)block;
            if (sb->apfs_magic != APFS_MAGIC || sb->apfs_fs_flags != APFS_FS_UNENCRYPTED ||
                memcmp(sb->apfs_vol_uuid, volume, 16) ||
                memcmp(sb->apfs_volname, label, strlen(label) + 1)) return 0;
            ++found;
        }
    }
    return found == 1;
}

int apfs_build(uint64_t size, const char *label)
{
    static char name[256], container_id[37], volume_id[37];
    if (started) return -1;
    started = 1;
    if (size < 268394496 || size > (uint64_t)INT64_MAX || size % BLOCK ||
        !valid_label(label, sizeof name - 1)) return -1;
    strcpy(name, label);
    uuid_t container, volume;
    uuid_generate_random(container);
    uuid_generate_random(volume);
    if (uuid_is_null(container) || uuid_is_null(volume) || !memcmp(container, volume, 16))
        return -1;
    uuid_unparse_lower(container, container_id);
    uuid_unparse_lower(volume, volume_id);
    capacity = size;
    param->main_blkcnt = param->block_count = size / BLOCK;
    param->blocksize = BLOCK;
    param->main_uuid = container_id;
    param->vol_uuid = volume_id;
    param->label = name;
    if (setjmp(failure)) {
        generating = 0;
        return -1;
    }
    generating = 1;
    make_container();
    generating = 0;
    ready = complete(name, container, volume);
    return ready ? 0 : -1;
}

int apfs_emit(int (*callback)(void *, off_t, const void *, size_t), void *ctx)
{
    if (!ready || emitted || !callback) return -1;
    emitted = 1;
    for (size_t i = 0; i < write_count; ++i) {
        if (!writes[i].pos && callback(ctx, 0, NULL, 0)) return -1;
        if (callback(ctx, (off_t)writes[i].pos, writes[i].data, BLOCK)) return -1;
    }
    return callback(ctx, 0, NULL, 0) ? -1 : 0;
}

int apfs_expected(uint64_t pos, void *out, size_t n)
{
    if (!ready || !out || !n || pos >= capacity || n > capacity - pos) return -1;
    memset(out, 0, n);
    /* Resolve overlaps in generation order, including checkpoint zeroing. */
    for (size_t i = 0; i < write_count; ++i) {
        uint64_t base = writes[i].pos;
        uint64_t start = base > pos ? base : pos;
        uint64_t end = base + BLOCK < pos + n ? base + BLOCK : pos + n;
        if (start < end)
            memcpy((unsigned char *)out + (start - pos),
                   writes[i].data + (start - base), end - start);
    }
    return 0;
}
