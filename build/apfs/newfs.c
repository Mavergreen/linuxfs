#include "writer.h"
#include "media-darwin.h"
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

struct target {
    const char *path;
    int fd;
    struct media_binding binding;
};

static int current(void *context)
{
    struct target *t = context;
    return media_darwin_recheck(t->fd, t->path, &t->binding);
}

static ssize_t read_at(void *context, void *buf, size_t n, off_t pos)
{
    return pread(((struct target *)context)->fd, buf, n, pos);
}

static ssize_t write_at(void *context, const void *buf, size_t n, off_t pos)
{
    return pwrite(((struct target *)context)->fd, buf, n, pos);
}

static int flush(void *context)
{
    return fsync(((struct target *)context)->fd);
}

int main(int argc, char **argv)
{
    if (argc != 4 || strcmp(argv[1], "-v") || strncmp(argv[3], "/dev/rdisk", 10) ||
        geteuid() || !strchr(argv[3] + 10, 's')) return 2;
    /* Keep all diagnostic streams separate from the raw descriptor. */
    for (int fd = 0; fd < 3; ++fd)
        if (fcntl(fd, F_GETFD) < 0) return 2;
    struct target target = {.path = argv[3]};
    target.fd = media_darwin_open_formatter(target.path);
    if (target.fd < 0) {
        perror("APFS exclusive GPT partition admission");
        return 1;
    }
    if (target.fd < 3) {
        close(target.fd);
        return 1;
    }
    int result = 1, non_gpt = 0;
    if (media_darwin_bind(target.fd, target.path, &target.binding)) {
        if (!target.binding.is_gpt) {
            non_gpt = 1;
        } else {
            uint32_t block_size = target.binding.physical_block > target.binding.logical_block
                ? target.binding.physical_block : target.binding.logical_block;
            const struct slice_io io = {&target, target.binding.range.length, block_size,
                                        current, read_at, write_at, flush};
            result = apfs_erase(&io, argv[2]);
        }
    }
    if (close(target.fd)) {
        perror("APFS close");
        return 1;
    }
    if (non_gpt) {
        fputs("APFS requires a GPT partition.\n", stderr);
        return 1;
    }
    if (result) {
        fputs("APFS format failed. Requires a supported GPT partition. Check media before reuse.\n", stderr);
        return 1;
    }
    return 0;
}
