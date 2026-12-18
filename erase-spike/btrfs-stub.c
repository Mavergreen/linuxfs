/* Dry exclusive probe called by the refusing stub, never a formatter. */
#include "media-darwin.c"
#include "btrfs-ahci-read.h"
#include "btrfs-stub-scan.h"
#include <zlib.h>

#define READ_FLAGS (O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)

static int target(const char *run, char *disk, uint64_t *id)
{
    char path[96], data[80], ident[19], extra;
    struct stat st;
    if (geteuid() || !*run || strlen(run)>32 ||
        strspn(run,"0123456789-")!=strlen(run)) return 0;
    snprintf(path,sizeof path,"/var/db/linuxfs-btrfs-observe-%s",run);
    int fd=open(path,READ_FLAGS);
    if (fd<0) return 0;
    int ok=!fstat(fd,&st) && S_ISREG(st.st_mode) && !st.st_uid &&
        !(st.st_mode&077) && st.st_nlink==1 && st.st_size>0 &&
        st.st_size<(off_t)sizeof data && read(fd,data,sizeof data)==st.st_size;
    if (close(fd) || !ok) return 0;
    data[st.st_size]=0;
    if (strlen(data)!=(size_t)st.st_size ||
        sscanf(data,"%12s %18s %c",disk,ident,&extra)!=2 ||
        strncmp(disk,"disk",4) || !disk[4] ||
        strspn(disk+4,"0123456789")!=strlen(disk+4) ||
        strncmp(ident,"0x",2) || strspn(ident+2,"0123456789abcdef")!=strlen(ident+2))
        return 0;
    *id=strtoull(ident,NULL,16);
    return *id!=0;
}

static uint32_t word(const unsigned char *p)
{
    return p[0] | (uint32_t)p[1]<<8 | (uint32_t)p[2]<<16 | (uint32_t)p[3]<<24;
}

static int gpt(int fd, unsigned char *snapshot, int compare)
{
    static unsigned char head[START] __attribute__((aligned(4096)));
    static unsigned char tail[START] __attribute__((aligned(4096)));
    static const unsigned char linux_guid[16]={
        0xaf,0x3d,0xc6,0x0f,0x83,0x84,0x72,0x47,0x8e,0x79,0x3d,0x69,0xd8,0x47,0x7d,0xe4};
    const unsigned char *h=head+512, *t=tail+START-512, *table=head+1024;
    if (!exact(fd,head,sizeof head,0) || !exact(fd,tail,sizeof tail,DISK_BYTES-START) ||
        !media_gpt_slice_usable(h,t,512,DISK_BYTES/512,START,LENGTH) ||
        word(h+72)!=2 || word(h+76) || word(t+72)!=DISK_BYTES/512-33 || word(t+76) ||
        word(h+80)!=128 || word(h+84)!=128 ||
        memcmp(table,t-16384,16384) || crc32(0,table,16384)!=word(h+88) ||
        memcmp(table,linux_guid,16) || word(table+32)!=START/512 || word(table+36) ||
        word(table+40)!=(START+LENGTH)/512-1 || word(table+44)) return 0;
    for (unsigned i=1; i<128; ++i)
        if (memcmp(table+i*128,(unsigned char[16]){0},16)) return 0;
    if (compare)
        return !memcmp(snapshot,head,START) && !memcmp(snapshot+START,tail,START);
    memcpy(snapshot,head,START);
    memcpy(snapshot+START,tail,START);
    return 1;
}

static int identify(int fd, const char *path, uint64_t base, uint64_t size,
                    uint64_t whole, struct media_node *node)
{
    uint64_t id;
    return inspect(fd,1,base,size,&id) && extent(fd,path,node) &&
        node->id==id && node->whole==whole && node->extent.offset==base &&
        node->extent.length==size &&
        (base ? node->scheme && node->leaf && id!=whole : !node->scheme && id==whole);
}

static int alias_control(const char *block, uint64_t expected, int held)
{
    uint64_t id;
    int fd=open(block,READ_FLAGS);
    if (fd<0) return held && errno==EBUSY;
    int ok=!held && inspect(fd,0,START,LENGTH,&id) && id==expected;
    return !close(fd) && ok;
}

static int admitted(int disk, const char *parent, struct media_node whole,
                    int fd, const char *leaf, struct media_node child,
                    const char *block, unsigned char *edges)
{
    struct media_node now, peers[MOUNT_LIMIT];
    size_t count;
    int flags=fcntl(fd,F_GETFL);
    return flags>=0 && (flags&O_ACCMODE)==O_RDWR &&
        identify(disk,parent,0,DISK_BYTES,whole.id,&now) && same_node(whole,now) &&
        identify(fd,leaf,START,LENGTH,whole.id,&now) && same_node(child,now) &&
        slice_inventory(child,leaf,peers,&count) && !count &&
        mount_overlap(fd,leaf,0)==MEDIA_DISJOINT && gpt(disk,edges,1) &&
        alias_control(block,child.id,1);
}

int main(int argc, char **argv)
{
    char name[13], parent[32], leaf[40], block[40];
    uint64_t id;
    if (argc!=5 || strcmp(argv[2],"-v") || strcmp(argv[3],"SPIKETEST") ||
        !target(argv[1],name,&id)) return 2;
    snprintf(parent,sizeof parent,"/dev/r%s",name);
    snprintf(leaf,sizeof leaf,"%ss1",parent);
    snprintf(block,sizeof block,"/dev/%ss1",name);
    if (strcmp(leaf,argv[4])) return 2;
    int disk=open(parent,READ_FLAGS);
    if (disk<0) return 3;
    struct media_node whole, child;
    struct observation o;
    static unsigned char edges[START*2];
    int status=0, slice=-1;
    if (!identify(disk,parent,0,DISK_BYTES,id,&whole)) status=4;
    else if (!gpt(disk,edges,0)) status=5;
    else if ((slice=open(leaf,READ_FLAGS))<0) status=6;
    else if (!identify(slice,leaf,START,LENGTH,id,&child) ||
             child.extent.backing!=whole.extent.backing) status=7;
    if (slice>=0 && close(slice)) status=8;
    if (!status && !alias_control(block,child.id,0)) status=9;
    if (!status) {
        slice=open_formatter(leaf,&child);
        if (slice<0) status=10;
        else if (!admitted(disk,parent,whole,slice,leaf,child,block,edges)) status=11;
        else if (!compare_views(disk,slice,&o) || o.nonzero) status=12;
        else if (!admitted(disk,parent,whole,slice,leaf,child,block,edges)) status=13;
        if (slice>=0 && close(slice)) status=14;
        if (!status && !alias_control(block,child.id,0)) status=15;
    }
    if (close(disk)) status=16;
    if (status) return status;
    printf("locked-blank %s %s %#" PRIx64 " %#" PRIx64 " %d %d %u %d %d ",
           argv[1],leaf,id,child.id,START,LENGTH,o.nonzero,o.first,o.last);
    for (size_t i=0;i<sizeof o.hash;++i) printf("%02x",o.hash[i]);
    puts("");
    return fflush(stdout) || ferror(stdout) ? 17 : 0;
}
