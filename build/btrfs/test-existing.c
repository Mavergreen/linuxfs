/* Receive a complete image from a pipe. Simulate all I/O in private memory. */
#include "writer.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

enum { SIZE = 268394496 };
static unsigned char *image;
static unsigned resets, writes, flushes, first_reads;
static int fault;

static int current(void *ctx)
{
    assert(ctx==image);
    return !(fault==1 && resets);
}

static ssize_t read_at(void *ctx, void *buf, size_t n, off_t pos)
{
    assert(ctx==image && n && pos>=0 && pos<SIZE && n<=(size_t)(SIZE-pos));
    if (fault==2 && resets) return n-512;
    memcpy(buf,image+pos,n);
    if (!pos && ++first_reads == 4 && fault==8) ((char *)buf)[0]^=1;
    if (!pos && first_reads == 2 && fault==9) ((char *)buf)[0]^=1;
    return n;
}

static ssize_t write_at(void *ctx, const void *buf, size_t n, off_t pos)
{
    static const unsigned char zero[131072];
    assert(ctx==image && pos>=0 && pos<SIZE && n<=(size_t)(SIZE-pos));
    if (!flushes) {
        assert(n && n<=sizeof zero && !memcmp(buf,zero,n));
        ++resets;
        if (fault==3) return n-512;
        if (fault==4 && resets==1) return n;
    } else ++writes;
    memcpy(image+pos,buf,n);
    return n;
}

static int flush(void *ctx)
{
    assert(ctx==image);
    ++flushes;
    return fault==5;
}

int main(void)
{
    struct stat in,out;
    if (fstat(0,&in) || !S_ISFIFO(in.st_mode) ||
        fstat(1,&out) || !S_ISFIFO(out.st_mode)) return 2;
    image=malloc(SIZE);
    if (!image || fread(image,1,SIZE,stdin)!=SIZE || getchar()!=EOF || ferror(stdin)) return 2;
    unsigned char old[16];
    memcpy(old,image+65536+32,16);
    for (fault=1; fault<=10; ++fault) {
        pid_t pid=fork();
        assert(pid>=0);
        if (!pid) {
            if (fault==6) image[1080]=1;
            if (fault==7) image[67108864]^=1;
            if (fault==10) memset(image,0,5U<<20);
            struct slice_io io={image,SIZE,current,read_at,write_at,flush};
            assert(btrfs_erase(&io,"Fresh") && !writes);
            if (fault>=6) assert(!resets && !flushes);
            else if (fault<=3) assert(resets==1 && !flushes);
            else assert(resets && flushes==1);
            _exit(0);
        }
        int status;
        if (waitpid(pid,&status,0)!=pid || !WIFEXITED(status) || WEXITSTATUS(status)) return 3;
    }
    fault=0;
    struct slice_io io={image,SIZE,current,read_at,write_at,flush};
    if (btrfs_erase(&io,"Fresh") || !resets || !writes || !flushes ||
        !memcmp(image+65536+32,old,16) || memcmp(image+65536+299,"Fresh",6)) return 4;
    fprintf(stderr,"10 refusal cases passed, cleared %u chunks and replayed %u writes\n",resets,writes);
    return fwrite(image,1,SIZE,stdout)!=SIZE || fflush(stdout) || ferror(stdout);
}
