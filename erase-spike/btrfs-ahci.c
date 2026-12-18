#include "btrfs-ahci-read.h"

int main(int argc, char **argv)
{
    const char *nonce = getenv("LINUXFS_ERASE_SPIKE_NONCE");
    const char *hex = "0123456789abcdef";
    unsigned char marker[512] = {0};
    uint64_t before, after, expected, attested;
    char *end;
    if (argc != 6 || !nonce || strlen(nonce) != 64 || strspn(nonce, hex) != 64 ||
        strlen(argv[4]) != 64 || strspn(argv[4], hex) != 64) return 2;
    const char *node = argv[1], *kind = argv[2];
    int raw = !strncmp(node, "/dev/rdisk", 10);
    if (!raw && strncmp(node, "/dev/disk", 9)) return 2;
    const char *num = node + (raw ? 10 : 9);
    size_t digits = strspn(num, "0123456789");
    int whole = !strcmp(kind, "whole"), tail = !strcmp(kind, "tail");
    if (!digits || (!whole && !tail && strcmp(kind, "zero")) ||
        strcmp(num + digits, whole ? "" : tail ? "s2" : "s1")) return 2;
    errno = 0;
    expected = strtoull(argv[3], &end, 16);
    if (errno || !expected || *end) return 2;
    attested = strtoull(argv[5], &end, 16);
    if (errno || !attested || *end) return 2;
    uint64_t base = whole ? 0 : tail ? 65 * MIB : MIB;
    uint64_t length = whole ? 256 * MIB : 64 * MIB;
    snprintf((char *)marker, sizeof marker, "linuxfs-content-end:%s", nonce);
    int fd = open(node, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) { failure("open"); return 5; }
    int status = 5;
    /* Only the attested ID admits a scan. The control varies expected alone. */
    if (inspect(fd, raw, base, length, &before) && before == attested) {
        int match = whole ? whole_matches(fd, argv[4], length) :
            scout_match_content(length, tail ? marker : NULL, read_at, &fd);
        if (match < 0) failure("scan");
        else if (!match) status = 4;
        else if (inspect(fd, raw, base, length, &after) && after == before)
            status = before == expected ? 0 : 3;
    }
    if (close(fd)) { failure("close"); return 5; }
    printf("%s %s expected=%#" PRIx64 " status=%d\n", node, kind, expected, status);
    return status;
}
