/* Shared read-only checks for the fixed AHCI fixture. */
#ifndef BTRFS_AHCI_READ_H
#define BTRFS_AHCI_READ_H
#include "btrfs-device-content.h"
#include <CommonCrypto/CommonDigest.h>
#include <IOKit/IOKitLib.h>
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define GETBASE _IOR('d', 73, uint64_t)
#define MIB (1024u * 1024u)

static int failure(const char *stage)
{
    fprintf(stderr, "%s errno=%d (%s)\n", stage, errno, strerror(errno));
    return 0;
}

static int unique_path(const char *path, io_registry_entry_t resolved)
{
    io_iterator_t iter;
    io_service_t media;
    int matches = 0, found = 0;
    if (IOServiceGetMatchingServices(kIOMasterPortDefault, IOServiceMatching("IOMedia"),
                                     &iter) != KERN_SUCCESS)
        return 0;
    while ((media = IOIteratorNext(iter))) {
        io_string_t candidate;
        if (IORegistryEntryInPlane(media, kIODeviceTreePlane)) {
            kern_return_t rc = IORegistryEntryGetPath(media, kIODeviceTreePlane, candidate);
            if (rc != KERN_SUCCESS) {
                fprintf(stderr, "device-tree path query failed kr=%d\n", rc);
                IOObjectRelease(media);
                IOObjectRelease(iter);
                return 0;
            }
            if (!strcmp(path, candidate)) {
                matches++;
                found |= IOObjectIsEqualTo(media, resolved);
            }
        }
        IOObjectRelease(media);
    }
    int valid = IOIteratorIsValid(iter);
    IOObjectRelease(iter);
    return valid && matches == 1 && found;
}

static int inspect(int fd, int raw, uint64_t base, uint64_t length, uint64_t *id)
{
    struct stat st;
    uint64_t start, count;
    uint32_t logical, physical;
    dk_firmware_path_t fw;
    char path[sizeof(fw.path) + 20];
    io_registry_entry_t entry;
    kern_return_t rc;

    if (fstat(fd, &st)) return failure("fstat");
    if (raw ? !S_ISCHR(st.st_mode) : !S_ISBLK(st.st_mode)) {
        fprintf(stderr, "unexpected alias type\n");
        return 0;
    }
#define QUERY(cmd, out) if (ioctl(fd, cmd, &out) < 0) return failure(#cmd)
    QUERY(GETBASE, start);
    QUERY(DKIOCGETBLOCKSIZE, logical);
    QUERY(DKIOCGETPHYSICALBLOCKSIZE, physical);
    QUERY(DKIOCGETBLOCKCOUNT, count);
    if (start != base || logical != 512 || physical != 512 || count != length / 512) {
        fprintf(stderr, "geometry base=%" PRIu64 " logical=%u physical=%u count=%" PRIu64 "\n",
                start, logical, physical, count);
        return 0;
    }
    memset(&fw, 0, sizeof fw);
    QUERY(DKIOCGETFIRMWAREPATH, fw);
#undef QUERY
    if (!memchr(fw.path, 0, sizeof fw.path) || fw.path[0] != '/' || !fw.path[1]) {
        fprintf(stderr, "invalid firmware path\n");
        return 0;
    }
    snprintf(path, sizeof path, "IODeviceTree:%s", fw.path);
    entry = IORegistryEntryFromPath(kIOMasterPortDefault, path);
    if (!entry || !IOObjectConformsTo(entry, "IOMedia") || !unique_path(path, entry)) {
        if (entry) IOObjectRelease(entry);
        fprintf(stderr, "firmware path did not uniquely resolve to canonical IOMedia: %s\n", path);
        return 0;
    }
    rc = IORegistryEntryGetRegistryEntryID(entry, id);
    IOObjectRelease(entry);
    if (rc != KERN_SUCCESS || !*id) {
        fprintf(stderr, "firmware registry ID failed kr=%d\n", rc);
        return 0;
    }
    printf("%s id=%#" PRIx64 " base=%" PRIu64 " length=%" PRIu64 " blocks=512/512\n",
           path, *id, start, length);
    return 1;
}

static ssize_t read_at(void *context, void *bytes, size_t n, off_t offset)
{
    return pread(*(int *)context, bytes, n, offset);
}

static int whole_matches(int fd, const char *digest, off_t length)
{
    static unsigned char buf[128 * 1024] __attribute__((aligned(4096)));
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    char hex[sizeof hash * 2 + 1];
    CC_SHA256_CTX ctx;
    if (length <= 0 || length % sizeof buf) return -1;
    if (!CC_SHA256_Init(&ctx)) return -1;
    for (off_t off = 0; off < length; off += sizeof buf) {
        ssize_t n;
        do { n = pread(fd, buf, sizeof buf, off); } while (n < 0 && errno == EINTR);
        if (n != sizeof buf) {
            if (n >= 0) errno = EIO;
            return -1;
        }
        if (!CC_SHA256_Update(&ctx, buf, sizeof buf)) return -1;
    }
    if (!CC_SHA256_Final(hash, &ctx)) return -1;
    for (size_t i = 0; i < sizeof hash; i++)
        snprintf(hex + 2*i, 3, "%02x", hash[i]);
    return !strcmp(hex, digest);
}

#endif
