/* Test the memory generator and stream its writes to a pipe for Linux checks. */
#include "apfs.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

static uint64_t capacity, fail;
static unsigned calls, barriers, writes;
static unsigned char header[4096];

static int record(void *ctx, off_t pos, const void *data, size_t n)
{
    assert(ctx == &capacity);
    if (++calls == fail)
        return 1;
    if (!data) {
        assert(!pos && !n && writes && barriers < 2);
        ++barriers;
    } else {
        assert(n == sizeof header && pos >= 0 && !(pos % n) && (uint64_t)pos <= capacity - n);
        assert(barriers == (unsigned)(pos == 0));
        if (!pos) memcpy(header, data, n);
        ++writes;
        if (!fail) {
            printf("%lld\n", (long long)pos);
            assert(fwrite(data, 1, n, stdout) == n);
        }
    }
    return 0;
}

int main(int argc, char **argv)
{
    struct stat out;
    if (argc != 4 || fstat(1, &out) || !S_ISFIFO(out.st_mode)) return 2;
    capacity = strtoull(argv[1], NULL, 10);
    fail = strtoull(argv[3], NULL, 10);
    unsigned char buf[4096];
    assert(apfs_expected(0, buf, sizeof buf));
    assert(apfs_emit(record, &capacity) && !calls);
    int invalid = apfs_build(capacity, argv[2]);
    if (fail == UINT64_MAX) {
        assert(invalid && apfs_emit(record, &capacity) && !calls);
        return 0;
    }
    assert(!invalid);
    int failed = apfs_emit(record, &capacity);
    assert(apfs_emit(record, &capacity));
    if (fail) {
        assert(failed && calls == fail);
        return 0;
    }
    assert(!failed && barriers == 2 && writes > 2);
    assert(!memcmp(header+32, "NXSB", 4));
    assert(!apfs_expected(1, buf, sizeof buf-1) && !memcmp(header+1, buf, sizeof buf-1));
    assert(!apfs_expected(8192, buf, sizeof buf) && !memcmp(header, buf, sizeof buf));
    assert(apfs_expected(UINT64_MAX, buf, 1) && apfs_expected(capacity-1, buf, 2));
    assert(!apfs_expected(capacity-sizeof buf, buf, sizeof buf));
    for (size_t i=0; i<sizeof buf; ++i) assert(!buf[i]);
    assert(apfs_build(capacity, argv[2]) != 0);
    fprintf(stderr, "%llu bytes: %u writes and %u flushes\n",
            (unsigned long long)capacity, writes, barriers);
    return fflush(stdout) != 0;
}
