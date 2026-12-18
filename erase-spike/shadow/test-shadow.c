/* Local Mavericks unit test. Link with shadow.c alone, never the guest probe. */
#include <assert.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "../media-darwin.h"
#include "shadow.h"

static int fault, stale;
static int validate(const struct dry_fixture *f, int fd)
{
    (void)f;
    (void)fd;
    return stale;
}

static int duplicate(const struct dry_fixture *f, int fd)
{
    return fault == 1 || validate(f, fd);
}

int btrfs_scout_format_fd(int owner)
{
    unsigned char buf[1024] = { 1 };
    off_t end = 256 * 1024 * 1024;
    int copy = scout_dup(owner);
    if (copy < 0) return 0;
    assert(scout_pwrite(owner, buf, 512, end - 512) == 512);
    memset(buf, 0, sizeof buf);
    assert(scout_pread(copy, buf, 512, end - 512) == 512 && buf[0] == 1);
    assert(!scout_fsync(copy));
    switch (fault) {
    case 2: assert(scout_pwrite(copy, buf, 1024, end - 512) < 0); break;
    case 3: assert(scout_pread(copy, buf, 512, -512) < 0); break;
    case 4: assert(scout_pwrite(copy, buf, 0, 0) < 0); break;
    case 5: assert(scout_pwrite(copy, buf, SIZE_MAX - 511, 0) < 0); break;
    case 6: assert(scout_pwrite(copy, buf, 512, 1) < 0); break;
    case 7: assert(scout_pread(copy, buf, 511, 0) < 0); break;
    case 8: assert(scout_fsync(STDIN_FILENO) < 0); break;
    case 9: stale = 1; assert(scout_fsync(copy) < 0); stale = 0; break;
    case 10: return 0;
    case 11: assert(scout_dup(owner) < 0); break;
    case 12: assert(fcntl(owner, F_SETFL, O_APPEND) == 0); break;
    }
    assert(!close(copy));
    return fault == 13 ? -1 : 0;
}

int main(int argc, char **argv)
{
    assert(argc == 2);
    fault = atoi(argv[1]);
    struct dry_fixture f = { .length = 256 * 1024 * 1024 };
    FILE *file = tmpfile();
    assert(file);
    assert((shadow_format(&f, fileno(file), validate, duplicate) != 0) == (fault != 0));
    assert(!fseek(file, 0, SEEK_END) && !ftell(file));
    assert(!fclose(file));
    assert((shadow_export() != 0) == (fault != 0));
    assert(shadow_export() < 0);
    return 0;
}
