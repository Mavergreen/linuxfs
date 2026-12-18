/* Link in place of the upstream constructor. No descriptor or path access. */
#include "apfs.h"
#include <assert.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <unistd.h>

extern void *get_zeroed_blocks(uint64_t count);
extern void apfs_writeall(void *buf, uint64_t count, uint64_t bno);
extern void system_error(void);
static int fault;

void make_container(void)
{
    void *block = get_zeroed_blocks(1);
    apfs_writeall(block, 1, 1);
    switch (fault) {
    case 0: system_error(); break;
    case 1: get_zeroed_blocks(UINT64_MAX); break;
    case 2: get_zeroed_blocks(0); break;
    case 3: apfs_writeall(get_zeroed_blocks(1), 1, UINT64_MAX); break;
    case 4: apfs_writeall(get_zeroed_blocks(2), 2, 65525); break;
    case 5: apfs_writeall(get_zeroed_blocks(1), 2, 3); break;
    case 6: apfs_writeall(block, 1, 1); break;
    case 7: apfs_writeall((char *)get_zeroed_blocks(1)+1, 1, 3); break;
    case 8: apfs_writeall(NULL, 1, 3); break;
    case 9: break;
    case 10:
        apfs_writeall(get_zeroed_blocks(1), 1, 2);
        apfs_writeall(get_zeroed_blocks(1), 1, 0);
        break;
    }
    if (fault < 9) abort(); /* First nine faults must stop construction immediately. */
}

static int unreachable(void *ctx, off_t pos, const void *data, size_t n)
{
    (void)ctx; (void)pos; (void)data; (void)n;
    abort();
}

int main(void)
{
    for (fault=0; fault<=10; ++fault) {
        pid_t pid = fork();
        assert(pid >= 0);
        if (!pid) {
            unsigned char buf[4096];
            assert(apfs_build(268394496, "Test"));
            assert(apfs_emit(unreachable, NULL));
            assert(apfs_expected(0, buf, sizeof buf));
            _exit(0);
        }
        int status;
        assert(waitpid(pid, &status, 0) == pid && WIFEXITED(status) && !WEXITSTATUS(status));
    }
    return 0;
}
