/* The fixed 10.9.5 diskutil geometry measured in run 50258782546. */
#include <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <stdint.h>
#include <string.h>
#include <sys/types.h>

enum { DISK_BYTES = 524288 * 512, START = 40 * 512, LENGTH = 524208 * 512 };
struct observation {
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    unsigned nonzero;
    int first, last;
};

static int exact(int fd, void *buf, size_t n, off_t pos)
{
    ssize_t got;
    do { got = pread(fd, buf, n, pos); } while (got < 0 && errno == EINTR);
    return got == (ssize_t)n;
}

static int compare_views(int disk, int slice, struct observation *o)
{
    static unsigned char a[128*1024] __attribute__((aligned(4096)));
    static unsigned char b[sizeof a] __attribute__((aligned(4096)));
    CC_SHA256_CTX ctx;
    o->nonzero = 0;
    o->first = o->last = -1;
    if (!CC_SHA256_Init(&ctx)) return 0;
    for (int pos=0; pos<LENGTH;) {
        size_t n=LENGTH-pos;
        if (n>sizeof a) n=sizeof a;
        if (!exact(slice,a,n,pos) || !exact(disk,b,n,START+pos) ||
            memcmp(a,b,n) || !CC_SHA256_Update(&ctx,a,n)) return 0;
        for (size_t i=0; i<n; i++) {
            if (!a[i]) continue;
            if (!o->nonzero++) o->first=pos+(int)i;
            o->last=pos+(int)i;
        }
        pos+=(int)n;
    }
    return CC_SHA256_Final(o->hash,&ctx)==1;
}
