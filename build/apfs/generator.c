/* Generate one single-device APFS container with one unencrypted volume.
 * Link the upstream metadata constructors without the CLI or any file I/O.
 * Each allocation is private to one journal entry until the process exits. */
#include "apfs.h"
#include <setjmp.h>
#include <uuid/uuid.h>
#include <apfs/checksum.h>
#include "mkapfs.h"
#include "super.h"

enum { BLOCK = 4096, LIMIT = 2048 };
static unsigned char pool[BLOCK * LIMIT] __attribute__((aligned(BLOCK)));
static unsigned lengths[LIMIT], allocated;
static struct {
    uint64_t pos;
    unsigned char *data;
} writes[LIMIT];
static unsigned count;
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

void *get_zeroed_blocks(u64 blocks)
{
    if (!generating || !blocks || blocks > LIMIT - allocated)
        fatal("block pool exhausted");
    unsigned first = allocated;
    lengths[first] = (unsigned)blocks;
    allocated += (unsigned)blocks;
    return pool + first * BLOCK;
}

void apfs_writeall(void *buf, u64 blocks, u64 bno)
{
    uintptr_t delta = (uintptr_t)buf - (uintptr_t)pool;
    if (!generating || delta >= sizeof pool || delta % BLOCK ||
        !blocks || blocks != lengths[delta / BLOCK] ||
        bno >= capacity / BLOCK || blocks > capacity / BLOCK - bno ||
        blocks > LIMIT - count)
        fatal("invalid block range");
    lengths[delta / BLOCK] = 0;
    for (unsigned i=0; i<blocks; ++i) {
        writes[count].pos = (bno + i) * BLOCK;
        writes[count++].data = pool + delta + i * BLOCK;
    }
}

/* Only accept a complete journal with matching primary and checkpoint
 * containers. Block zero must appear once and be the final write. */
static int complete(const char *label, const uuid_t container, const uuid_t volume)
{
    if (count != allocated || count < 3 || writes[count-1].pos ||
        writes[count-2].pos != CPOINT_SB_BNO * BLOCK) return 0;
    const struct apfs_nx_superblock *nx = (void *)writes[count-1].data;
    if (nx->nx_magic != APFS_NX_MAGIC || nx->nx_block_size != BLOCK ||
        nx->nx_block_count != capacity / BLOCK ||
        nx->nx_incompatible_features != APFS_NX_INCOMPAT_VERSION2 ||
        memcmp(nx->nx_uuid, container, 16) ||
        memcmp(nx, writes[count-2].data, BLOCK)) return 0;
    int found = 0;
    for (unsigned i=0; i<count; ++i) {
        uint64_t pos = writes[i].pos;
        unsigned char *block = writes[i].data;
        if (!pos && i != count-1) return 0;
        if (pos != FIRST_VOL_BNO * BLOCK && i < count-2) continue;
        struct apfs_obj_phys *obj = (void *)block;
        if (obj->o_cksum != fletcher64(block + 8, BLOCK - 8)) return 0;
        if (pos == FIRST_VOL_BNO * BLOCK) {
            const struct apfs_superblock *sb = (void *)block;
            if (sb->apfs_magic != APFS_MAGIC || sb->apfs_fs_flags != APFS_FS_UNENCRYPTED ||
                memcmp(sb->apfs_vol_uuid, volume, 16) ||
                memcmp(sb->apfs_volname, label, strlen(label)+1)) return 0;
            ++found;
        }
    }
    return found == 1;
}

int apfs_build(uint64_t size, const char *label)
{
    static char name[12], container_id[37], volume_id[37];
    if (started) return -1;
    started = 1;
    if (size < 268394496 || size > (64ULL << 30) || size % BLOCK ||
        !label || !*label || strlen(label) >= sizeof name) return -1;
    for (const unsigned char *p=(const unsigned char *)label; *p; ++p)
        if (*p < 32 || *p > 126 || *p == '/' || *p == ':') return -1;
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
    for (unsigned i=0; i<count; ++i) {
        if (!writes[i].pos && callback(ctx, 0, NULL, 0)) return -1;
        if (callback(ctx, (off_t)writes[i].pos, writes[i].data, BLOCK)) return -1;
    }
    return callback(ctx, 0, NULL, 0) ? -1 : 0;
}

int apfs_expected(uint64_t pos, void *out, size_t n)
{
    if (!ready || !out || !n || pos >= capacity || n > capacity-pos) return -1;
    memset(out, 0, n);
    /* Resolve overlaps in generation order, including checkpoint zeroing. */
    for (unsigned i=0; i<count; ++i) {
        uint64_t base = writes[i].pos;
        uint64_t start = base > pos ? base : pos;
        uint64_t end = base + BLOCK < pos + n ? base + BLOCK : pos + n;
        if (start < end)
            memcpy((unsigned char *)out + (start-pos), writes[i].data + (start-base), end-start);
    }
    return 0;
}
