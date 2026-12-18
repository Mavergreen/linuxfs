/* Guest-only dry observation. No formatter, fallback path or disk write. */
#include "btrfs-ahci-read.h"
#include "media-darwin.h"

static int receipt(const char *nonce)
{
    const char *run = getenv("LINUXFS_ERASE_SPIKE_RUN");
    char path[96], buf[65];
    struct stat st;
    if (geteuid() || !run || !*run || strlen(run) > 32 ||
        strspn(run, "0123456789-") != strlen(run)) return 0;
    snprintf(path, sizeof path, "/var/db/linuxfs-erase-spike-%s", run);
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return 0;
    int ok = !fstat(fd, &st) && S_ISREG(st.st_mode) && !st.st_uid &&
        !(st.st_mode & 077) && st.st_size == 64 && read(fd, buf, sizeof buf) == 64 &&
        !memcmp(buf, nonce, 64);
    return !close(fd) && ok;
}

static int check(const struct dry_fixture *f, int fd)
{
    uint64_t whole, leaf;
    if (!inspect(f->parent_fd, 1, 0, 384 * MIB, &whole) ||
        !inspect(fd, 1, f->base, f->length, &leaf)) return 5;
    if (whole != f->whole || leaf != f->leaf) return 5;
    if (whole != f->expected_whole) return 6;
    return leaf == f->expected_leaf ? 0 : 3;
}

static int alias_control(const struct dry_fixture *f, int held)
{
    char block[40];
    uint64_t id;
    snprintf(block, sizeof block, "/dev/%s", f->path + strlen("/dev/r"));
    int fd = open(block, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        if (!held || errno != EBUSY) return failure("alias control");
        printf("%s read refused EBUSY while raw held\n", block);
        return 1;
    }
    int ok = !held && inspect(fd, 0, f->base, f->length, &id) && id == f->leaf;
    return !close(fd) && ok;
}

static int content_status(const struct dry_fixture *f, int fd)
{
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0 || (flags & O_ACCMODE) != O_RDWR) return 5;
    int blank = scout_match_content(f->length, NULL, read_at, &fd);
    if (blank < 0) { failure("held scan"); return 5; }
    return blank ? 0 : 4;
}

static int marked_peer(const struct dry_fixture *f, const char *disk)
{
    char path[40];
    uint64_t id;
    snprintf(path, sizeof path, "/dev/r%ss2", disk);
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return failure("peer open");
    unsigned char marker[512] = {0};
    snprintf((char *)marker, sizeof marker, "linuxfs-content-end:%s",
             getenv("LINUXFS_ERASE_SPIKE_NONCE"));
    int ok = inspect(fd, 1, f->sibling_base, f->sibling_length, &id) && id == f->sibling &&
        scout_match_content(f->sibling_length, marker, read_at, &fd) == 1 &&
        inspect(fd, 1, f->sibling_base, f->sibling_length, &id) && id == f->sibling;
    if (close(fd) || !ok) return 0;
    printf("%s read-only sibling marker matched\n", path);
    return 1;
}

static int scan(const struct dry_fixture *f, int fd)
{
    if (!alias_control(f, 1)) return 5;
    int result = content_status(f, fd);
    if (result) return result;
    if (check(f, fd) || !alias_control(f, 1)) return 5;

    /* Exercise the tree's duplicate lifetime without linking the writer. */
    int copy = fcntl(fd, F_DUPFD_CLOEXEC, 3);
    if (copy < 0) { failure("tree duplicate"); return 5; }
    int flags = fcntl(copy, F_GETFD);
    result = 5;
    if (flags >= 0 && (flags & FD_CLOEXEC) && !check(f, copy) && alias_control(f, 1)) {
        printf("held owner=%d duplicate=%d CLOEXEC verified\n", fd, copy);
        result = content_status(f, copy);
        if (check(f, copy) || !alias_control(f, 1)) result = 5;
    }
    if (close(copy)) { failure("tree duplicate close"); return 5; }
    if (result) return result;
    printf("closed duplicate=%d rechecking owner=%d\n", copy, fd);
    if (check(f, fd) || !alias_control(f, 1)) return 5;
    result = content_status(f, fd);
    if (result || check(f, fd) || !alias_control(f, 1)) return 5;
    puts("owner blank and block alias excluded after duplicate close");
    return 0;
}

static int parse_id(const char *s, uint64_t *id)
{
    if (strncmp(s, "0x", 2) || strlen(s) > 18 ||
        strspn(s + 2, "0123456789abcdef") != strlen(s + 2)) return 0;
    *id = strtoull(s, NULL, 16);
    return *id != 0;
}

int main(int argc, char **argv)
{
    const char *nonce = getenv("LINUXFS_ERASE_SPIKE_NONCE");
    const char *hex = "0123456789abcdef";
    char parent[32], path[40];
    struct dry_fixture f;
    if (argc != 9 || !nonce || strlen(nonce) != 64 || strspn(nonce, hex) != 64 ||
        strncmp(argv[1], "disk", 4) || !argv[1][4] || strlen(argv[1]) > 12 ||
        strspn(argv[1]+4, "0123456789") != strlen(argv[1]+4) ||
        strcmp(argv[2], "1") ||
        !parse_id(argv[3], &f.expected_whole) || !parse_id(argv[4], &f.expected_leaf) ||
        !parse_id(argv[7], &f.whole) || !parse_id(argv[8], &f.leaf) ||
        !parse_id(argv[5], &f.sibling) || f.whole == f.leaf || f.whole == f.sibling ||
        f.leaf == f.sibling || strlen(argv[6]) != 64 ||
        strspn(argv[6], hex) != 64 || !receipt(nonce)) return 2;
    snprintf(parent, sizeof parent, "/dev/r%s", argv[1]);
    snprintf(path, sizeof path, "%ss%s", parent, argv[2]);
    f.parent = parent;
    f.path = path;
    f.length = 256 * MIB;
    f.base = MIB;
    f.sibling_base = f.base + f.length;
    f.sibling_length = 64 * MIB;
    f.parent_fd = open(parent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (f.parent_fd < 0) { failure("parent"); return 5; }
    unsigned char sector[512] __attribute__((aligned(4096)));
    unsigned char marker[512] = {0};
    snprintf((char *)marker, sizeof marker, "linuxfs-scratch:%s", nonce);
    uint64_t id;
    int status = 5;
    if (inspect(f.parent_fd, 1, 0, 384 * MIB, &id) && id == f.whole &&
        pread(f.parent_fd, sector, sizeof sector, 32768) == sizeof sector &&
        !memcmp(sector, marker, sizeof sector) && whole_matches(f.parent_fd, argv[6], 384 * MIB) == 1 &&
        alias_control(&f, 0) && marked_peer(&f, argv[1])) {
        status = media_darwin_dry(&f, check, scan);
        if (!alias_control(&f, 0) || !marked_peer(&f, argv[1])) status = 5;
    }
    if (close(f.parent_fd)) return 5;
    printf("dry %s status=%d\n", path, status);
    return status;
}
