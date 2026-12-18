/* Conservative recognition of a single-device Btrfs source for Erase.
 * Packed little-endian records from btrfs-progs 6.14 btrfs_tree.h.
 * Require two consistent CRC32C superblocks and both copies of a single
 * leaf chunk tree. No offset read from this tree is ever a write target. */
#include "writer.h"
#include <errno.h>
#include <string.h>

enum { BLOCK = 4096, NODE = 16384 };
enum {
    FSID = 32, BYTENR = 48, FLAGS = 56, MAGIC = 64, GENERATION = 72,
    ROOT = 80, CHUNK_ROOT = 88, LOG_ROOT = 96, TOTAL = 112, USED = 120,
    DEVICES = 136, SECTOR = 144, NODE_SIZE = 148, STRIPE_SIZE = 156,
    ARRAY_SIZE = 160, CHUNK_GENERATION = 164, COMPAT = 172, RO_COMPAT = 180,
    INCOMPAT = 188, CSUM_TYPE = 196, DEVICE = 201, DEV_UUID = 267,
    DEV_FSID = 283, METADATA_UUID = 571, SYSTEM_ARRAY = 811,
    BACKUPS = SYSTEM_ARRAY+2048, BACKUP_SIZE = 168, BACKUP_DEVICES = 112
};

static uint32_t le32(const unsigned char *p)
{
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 |
        (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

static uint64_t le64(const unsigned char *p)
{
    return le32(p) | (uint64_t)le32(p+4) << 32;
}

static int intact(const unsigned char *b, size_t size)
{
    static const unsigned char unused[28];
    uint32_t crc = UINT32_MAX;
    if (memcmp(b+4, unused, sizeof unused))
        return 0;
    for (unsigned i=32; i<size; ++i) {
        crc ^= b[i];
        for (unsigned bit=0; bit<8; ++bit)
            crc = (crc >> 1) ^ ((crc & 1) ? 0x82f63b78u : 0);
    }
    return ~crc == le32(b);
}

static int extent(uint64_t limit, uint64_t start, uint64_t length)
{
    return start && !(start % BLOCK) && length && !(length % BLOCK) &&
        start < limit && length <= limit-start;
}

/* One system chunk in DUP profile. Both stripes must name this device. */
static int local_system_chunk(const unsigned char *b, uint64_t limit)
{
    const unsigned char *key = b+SYSTEM_ARRAY, *chunk = key+17;
    uint64_t length = le64(chunk);
    if (le32(b+ARRAY_SIZE) != 17+48+2*32 || le64(key) != 256 || key[8] != 228 ||
        !extent(limit,le64(key+9),length) || le64(chunk+8) != 2 ||
        le64(chunk+16) != 65536 || le64(chunk+24) != 0x22 ||
        le32(chunk+32) != 65536 || le32(chunk+36) != 65536 ||
        le32(chunk+40) != BLOCK || le32(chunk+44) != 0x00010002)
        return 0;
    uint64_t starts[2];
    for (unsigned i=0; i<2; ++i) {
        const unsigned char *stripe = chunk+48+32*i;
        starts[i] = le64(stripe+8);
        if (le64(stripe) != 1 || !extent(limit,starts[i],length) ||
            memcmp(stripe+16,b+DEV_UUID,16)) return 0;
    }
    return starts[0]+length <= starts[1] || starts[1]+length <= starts[0];
}

static int single(const unsigned char *b, uint64_t limit)
{
    static const unsigned char zero[16];
    const unsigned char *dev = b+DEVICE;
    uint64_t features = le64(b+INCOMPAT);
    /* Older multi-device topology falls outside this experiment, even
     * when current headers agree. Allow zero for an unused slot. */
    for (unsigned i=0; i<4; ++i)
        if (le64(b+BACKUPS+i*BACKUP_SIZE+BACKUP_DEVICES)>1)
            return 0;
    return le64(b+DEVICES)==1 && le64(b+FLAGS)==1 &&
        le64(b+GENERATION) && le64(b+CHUNK_GENERATION) &&
        le64(b+CHUNK_GENERATION)<=le64(b+GENERATION) &&
        extent(limit,le64(b+ROOT),NODE) && extent(limit,le64(b+CHUNK_ROOT),NODE) &&
        !le64(b+LOG_ROOT) && le64(b+TOTAL)==limit &&
        le64(b+USED)>0 && le64(b+USED)<=limit &&
        le32(b+SECTOR)==BLOCK && le32(b+NODE_SIZE)==NODE &&
        le32(b+STRIPE_SIZE)==BLOCK && !le64(b+COMPAT) &&
        le64(b+RO_COMPAT)==3 && (features==0x341 || features==0x361) &&
        !memcmp(b+METADATA_UUID,zero,16) && memcmp(b+FSID,zero,16) &&
        memcmp(b+DEV_UUID,zero,16) && !memcmp(b+FSID,b+DEV_FSID,16) &&
        le64(dev)==1 && le64(dev+8)==limit && le64(dev+16)>0 &&
        le64(dev+16)<=limit && le32(dev+24)==BLOCK &&
        le32(dev+28)==BLOCK && le32(dev+32)==BLOCK && !le64(dev+36) &&
        local_system_chunk(b,limit);
}

static int read_region(const struct slice_io *io, uint64_t pos, void *buf, size_t n)
{
    if (pos>=io->length || n>io->length-pos || pos%BLOCK) return 0;
    ssize_t got;
    do {
        if (!io->check(io->context)) return 0;
        got=io->read(io->context,buf,n,pos);
    } while (got==-1 && errno==EINTR);
    return got==(ssize_t)n;
}

static int mappings(const unsigned char *b, const unsigned char *t, uint64_t limit, uint64_t roots[2])
{
    /* Btrfs leaf header, followed by 25-byte keys and offsets to packed
     * records growing down from the end of the leaf. */
    enum { HEADER=101, KEY=25, MAX_ITEMS=128 };
    uint32_t count=le32(t+96), end=NODE-HEADER;
    uint64_t starts[2*MAX_ITEMS], lengths[2*MAX_ITEMS], last=0, allocated=0;
    unsigned stripes=0, system=0, root=0, data=0;
    if (!intact(t,NODE) || memcmp(t+32,b+FSID,16) ||
        le64(t+48)!=le64(b+CHUNK_ROOT) || le64(t+80)!=le64(b+CHUNK_GENERATION) ||
        le64(t+88)!=3 || t[100] || count<4 || count>MAX_ITEMS) return 0;
    for (unsigned i=0; i<count; ++i) {
        const unsigned char *key=t+HEADER+KEY*i;
        uint32_t pos=le32(key+17), size=le32(key+21);
        if (pos<KEY*count || pos>=end || size!=end-pos) return 0;
        end=pos;
        const unsigned char *item=t+HEADER+pos;
        if (!i) {
            if (le64(key)!=1 || key[8]!=216 || le64(key+9)!=1 || size!=98 ||
                memcmp(item,b+DEVICE,98)) return 0;
            continue;
        }
        if (le64(key)!=256 || key[8]!=228 || (size!=80 && size!=112)) return 0;
        uint64_t logical=le64(key+9), length=le64(item), type=le64(item+24);
        unsigned copies=(size-48)/32;
        if (!extent(limit,logical,length) || logical<last || le64(item+8)!=2 ||
            le64(item+16)!=65536 || le32(item+32)!=65536 ||
            le32(item+36)!=65536 || le32(item+40)!=BLOCK ||
            le32(item+44)!=0x10000u+copies) return 0;
        last=logical+length;
        if (type==0x22 && copies==2) {
            if (memcmp(key,b+SYSTEM_ARRAY,17) || memcmp(item,b+SYSTEM_ARRAY+17,size))
                return 0;
            ++system;
        } else if (type==0x24 && copies==2) {
            uint64_t address=le64(b+ROOT);
            if (address>=logical && address<last && NODE<=last-address) {
                ++root;
                for (unsigned j=0; j<2; ++j) {
                    uint64_t start=le64(item+48+32*j+8);
                    if (!extent(limit,start,length)) return 0;
                    roots[j]=start+(address-logical);
                }
            }
        } else if (type==1 && copies==1) ++data;
        else return 0;
        for (unsigned j=0; j<copies; ++j) {
            const unsigned char *stripe=item+48+32*j;
            uint64_t start=le64(stripe+8);
            if (le64(stripe)!=1 || memcmp(stripe+16,b+DEV_UUID,16) ||
                !extent(limit,start,length)) return 0;
            for (unsigned k=0; k<stripes; ++k)
                if (starts[k]<start+length && start<starts[k]+lengths[k]) return 0;
            starts[stripes]=start;
            lengths[stripes++]=length;
            allocated+=length;
        }
    }
    return system==1 && root==1 && data && allocated==le64(b+DEVICE+16);
}

#include "device-extents.h"

/* Verify identity, leaf boundaries and required root items. This is a
 * topology check. It cannot establish the integrity of file data. */
static int mapped_root(const struct slice_io *io, const unsigned char *b,
                       const unsigned char *chunks, const unsigned char *item, uint64_t id)
{
    static unsigned char copy[2][NODE] __attribute__((aligned(4096)));
    uint64_t address=le64(item+176), generation=le64(item+160);
    if (!generation || generation>le64(b+GENERATION) || generation!=le64(item+239) ||
        item[238]>7 || !extent(io->length,address,NODE)) return 0;
    /* mappings already verified every key, item boundary and DUP extent. */
    for (uint32_t i=1; i<le32(chunks+96); ++i) {
        const unsigned char *key=chunks+101+25*i;
        const unsigned char *chunk=chunks+101+le32(key+17);
        uint64_t logical=le64(key+9), length=le64(chunk);
        if (le64(chunk+24)!=0x24 || address<logical || length<NODE ||
            address-logical>length-NODE) continue;
        for (unsigned j=0; j<2; ++j)
            if (!read_region(io,le64(chunk+56+32*j)+(address-logical),copy[j],NODE))
                return 0;
        const unsigned char *node=copy[0];
        return !memcmp(node,copy[1],NODE) && intact(node,NODE) &&
            !memcmp(node+32,b+FSID,16) && le64(node+48)==address &&
            le64(node+80)==generation && le64(node+88)==id && node[100]==item[238] &&
            le32(node+96)<=(NODE-101)/(item[238] ? 33 : 25) &&
            (id!=4 || device_extents(chunks,node));
    }
    return 0;
}

static int root_leaf(const struct slice_io *io, const unsigned char *b,
                     const unsigned char *chunks, const unsigned char *t)
{
    enum { HEADER=101, KEY=25 };
    uint32_t count=le32(t+96), end=NODE-HEADER;
    if (!intact(t,NODE) || memcmp(t+32,b+FSID,16) || le64(t+48)!=le64(b+ROOT) ||
        le64(t+80)!=le64(b+GENERATION) || le64(t+88)!=1 || t[100] ||
        count<4 || count>(NODE-HEADER)/KEY) return 0;
    unsigned required=0, used=1;
    uint64_t addresses[5]={le64(b+ROOT)};
    for (uint32_t i=0; i<count; ++i) {
        const unsigned char *key=t+HEADER+KEY*i;
        uint32_t pos=le32(key+17), size=le32(key+21);
        if (pos<count*KEY || pos>=end || size!=end-pos) return 0;
        end=pos;
        if (key[8]!=132) continue;
        uint64_t id=le64(key);
        if (id==2 || id==4 || id==5 || id==7) {
            unsigned bit=1u<<(unsigned)id;
            if ((required&bit) || le64(key+9) || size!=439) return 0;
            const unsigned char *item=t+HEADER+pos;
            uint64_t address=le64(item+176);
            if (!mapped_root(io,b,chunks,item,id)) return 0;
            for (unsigned j=0; j<used; ++j)
                if (addresses[j]<address+NODE && address<addresses[j]+NODE) return 0;
            addresses[used++]=address;
            required |= bit;
        }
    }
    return required==((1u<<2)|(1u<<4)|(1u<<5)|(1u<<7));
}

int btrfs_single_source(const struct slice_io *io)
{
    static const unsigned char zero[65536];
    static unsigned char edge[65536] __attribute__((aligned(4096)));
    static unsigned char sb[2][BLOCK] __attribute__((aligned(4096)));
    static unsigned char tree[2][NODE] __attribute__((aligned(4096)));
    if (io->length<268394496 || io->length>(64ULL<<30) || io->length%BLOCK) return 0;
    for (unsigned i=0; i<2; ++i) {
        uint64_t pos=i ? 67108864 : 65536;
        if (!read_region(io,i ? io->length-sizeof edge : 0,edge,sizeof edge) ||
            memcmp(edge,zero,sizeof edge) || !read_region(io,pos,sb[i],BLOCK) ||
            !intact(sb[i],BLOCK) || memcmp(sb[i]+MAGIC,"_BHRfS_M",8) ||
            le64(sb[i]+BYTENR)!=pos || sb[i][CSUM_TYPE] || sb[i][CSUM_TYPE+1]) return 0;
    }
    const unsigned char *b=sb[0], *key=b+SYSTEM_ARRAY;
    if (memcmp(b+FSID,sb[1]+FSID,16) || memcmp(b+FLAGS,sb[1]+FLAGS,BLOCK-FLAGS) ||
        !single(b,io->length) || b[198] || b[199] || b[200]) return 0;
    uint64_t address=le64(b+CHUNK_ROOT), start=le64(key+9), length=le64(key+17);
    if (address<start || length<NODE || address-start>length-NODE) return 0;
    for (unsigned i=0; i<2; ++i)
        if (!read_region(io,le64(key+17+48+32*i+8)+(address-start),tree[i],NODE)) return 0;
    static unsigned char root[2][NODE] __attribute__((aligned(4096)));
    uint64_t roots[2]={0};
    if (memcmp(tree[0],tree[1],NODE) || !mappings(b,tree[0],io->length,roots)) return 0;
    for (unsigned i=0; i<2; ++i)
        if (!read_region(io,roots[i],root[i],NODE)) return 0;
    return !memcmp(root[0],root[1],NODE) && root_leaf(io,b,tree[0],root[0]);
}
