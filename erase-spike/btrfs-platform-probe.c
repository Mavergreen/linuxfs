/* Read-only Mavericks SDK measurements for the Btrfs portability scout. */
#include <sys/types.h>
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static int observe_mounts(void)
{
    struct statfs *mounts = NULL;
    int n = getmntinfo(&mounts, MNT_NOWAIT);
    if (n <= 0 || !mounts) {
        fputs("getmntinfo: no mount snapshot\n", stderr);
        return 1;
    }
    for (int i = 0; i < n; i++)
        printf("mount\t%s\t%s\t%s\n", mounts[i].f_mntfromname,
               mounts[i].f_mntonname, mounts[i].f_fstypename);
    return 0;
}

static int observe_node(const char *path, int with_geometry)
{
    struct stat st;
    if (lstat(path, &st) != 0) {
        perror(path);
        return 1;
    }
    if (!S_ISBLK(st.st_mode) && !S_ISCHR(st.st_mode)) {
        fputs("not a block or character device\n", stderr);
        return 1;
    }
    printf("node\t%s\t%s\t%u\t%u\n", path, S_ISBLK(st.st_mode) ? "block" : "char",
           (unsigned int)major(st.st_rdev), (unsigned int)minor(st.st_rdev));
    if (!with_geometry)
        return 0;

    int fd = open(path, O_RDONLY | O_NOFOLLOW);
    if (fd < 0) {
        perror(path);
        return 1;
    }
    uint32_t logical = 0, physical = 0;
    uint64_t count = 0;
    int rc = 1;
    struct stat opened;
    if (fstat(fd, &opened) != 0 || opened.st_rdev != st.st_rdev ||
        (opened.st_mode & S_IFMT) != (st.st_mode & S_IFMT)) {
        fputs("device node changed\n", stderr);
    } else if (ioctl(fd, DKIOCGETBLOCKSIZE, &logical) != 0 ||
               ioctl(fd, DKIOCGETPHYSICALBLOCKSIZE, &physical) != 0 ||
               ioctl(fd, DKIOCGETBLOCKCOUNT, &count) != 0) {
        perror("DKIOCGET");
    } else if (!logical || !physical || physical % logical || !count || count > UINT64_MAX / logical) {
        fputs("invalid device geometry\n", stderr);
    } else {
        printf("geometry\t%s\t%" PRIu32 "\t%" PRIu32 "\t%" PRIu64 "\t%" PRIu64 "\n",
               path, logical, physical, count, count * logical);
        rc = 0;
    }
    return close(fd) == 0 ? rc : 1;
}

int main(int argc, char **argv)
{
    if (argc == 2 && strcmp(argv[1], "mounts") == 0)
        return observe_mounts();
    if (argc == 3 && strcmp(argv[1], "node") == 0)
        return observe_node(argv[2], 0);
    if (argc == 3 && strcmp(argv[1], "geometry") == 0)
        return observe_node(argv[2], 1);
    fputs("usage: btrfs-platform-probe mounts | node DEVICE | geometry DEVICE\n", stderr);
    return 2;
}
