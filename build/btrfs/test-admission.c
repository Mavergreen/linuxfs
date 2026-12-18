/* No real opens or I/O. Exercise the executable's pre-admission checks. */
#include <assert.h>
#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
#include "media-darwin.h"
#include "writer.h"

static int missing, returned, opens, closes, binds, attempts;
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
    return 0;
}
int media_darwin_recheck(int fd, const char *path, const struct media_binding *binding)
{
    (void)fd; (void)path; (void)binding;
    abort();
}
int btrfs_write_blank(const struct slice_io *io, const char *label)
{
    (void)io; (void)label;
    ++attempts;
    return -1;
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
    for (missing=0; missing<3; ++missing)
        assert(candidate(4,args)==2 && !opens);
    missing=-1;
    uid=501;
    assert(candidate(4,args)==2 && !opens);
    uid=0;
    assert(candidate(3,args)==2 && !opens);
    for (returned=0; returned<3; ++returned)
        assert(candidate(4,args)==1 && !binds && closes==opens && !attempts);
    returned=3;
    assert(candidate(4,args)==1 && binds==1 && closes==4 && !attempts);
    puts("standard descriptors and rejected media binding passed");
    return 0;
}
