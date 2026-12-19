/* No real opens or I/O. Exercise the executable's pre-admission checks. */
#include <assert.h>
#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
#include "media-darwin.h"
#include "writer.h"

static int missing, returned, opens, closes, binds, attempts, bind_ok, bind_gpt;
static uint32_t bind_logical = 512, bind_physical = 512, seen_block;
static uid_t uid;

static uid_t fake_uid(void) { return uid; }
static int fake_fcntl(int fd, int op)
{
    assert(op==F_GETFD && fd>=0 && fd<3);
    return fd==missing ? -1 : 0;
}
static int fake_close(int fd)
{
    assert(fd==returned);
    ++closes;
    return 0;
}
int media_darwin_open_formatter(const char *path)
{
    assert(path);
    ++opens;
    return returned;
}
int media_darwin_bind(int fd, const char *path, struct media_binding *binding)
{
    assert(fd>=3 && path && binding);
    ++binds;
    if (!bind_ok) return 0;
    *binding = (struct media_binding){
        .range = {1, 0, 268394496},
        .logical_block = bind_logical,
        .physical_block = bind_physical,
        .is_gpt = bind_gpt,
    };
    return 1;
}
int media_darwin_recheck(int fd, const char *path, const struct media_binding *binding)
{
    (void)fd; (void)path; (void)binding;
    abort();
}
int btrfs_erase(const struct slice_io *io, const char *label)
{
    assert(io && label);
    seen_block = io->block_size;
    ++attempts;
    return 0;
}
#define main candidate
#define fcntl fake_fcntl
#define geteuid fake_uid
#define close fake_close
#include "newfs.c"
#undef main

int main(void)
{
    char *args[]={"mkfs.btrfs","-v","Test","/dev/rdisk42s1",NULL};
    char *whole[]={"mkfs.btrfs","-v","Test","/dev/rdisk42",NULL};
    char *empty[]={"mkfs.btrfs","-v","Test","/dev/rdisk",NULL};
    char *block[]={"mkfs.btrfs","-v","Test","/dev/disk42",NULL};
    for (missing=0; missing<3; ++missing)
        assert(candidate(4,args)==2 && !opens);
    missing=-1;
    uid=501;
    assert(candidate(4,args)==2 && !opens);
    uid=0;
    assert(candidate(3,args)==2 && !opens);
    assert(candidate(4,empty)==2 && !opens);
    assert(candidate(4,block)==2 && !opens);
    for (returned=0; returned<3; ++returned)
        assert(candidate(4,args)==1 && !binds && closes==opens && !attempts);
    returned=3;
    bind_ok=0;
    assert(candidate(4,args)==1 && binds==1 && closes==4 && !attempts);
    bind_ok=1;
    bind_gpt=0;
    bind_logical=4096;
    bind_physical=4096;
    assert(candidate(4,whole)==0 && binds==2 && closes==5 && attempts==1 && seen_block==4096);
    bind_gpt=1;
    bind_logical=512;
    bind_physical=4096;
    assert(candidate(4,args)==0 && binds==3 && closes==6 && attempts==2 && seen_block==4096);
    puts("standard descriptors, partitionless/non-GPT admission, and 4K binding passed");
    return 0;
}
