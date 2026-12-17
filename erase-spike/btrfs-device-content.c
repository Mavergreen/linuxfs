/* Experimental complete read-only predicate for the fixed 512-byte fixture. */
#define _POSIX_C_SOURCE 200809L
#include "btrfs-device-content.h"
#include <errno.h>
#include <stdlib.h>
#include <string.h>

#define CHUNK (128u * 1024)

int scout_match_content(uint64_t length, const unsigned char *last_sector,
                        ssize_t (*read_at)(void *, void *, size_t, off_t), void *context)
{
    static const unsigned char zeros[CHUNK];
    unsigned char *bytes;
    void *aligned;
    uint64_t offset;
    int error, result = 1;

    if (!read_at || !length || length > INT64_MAX || length % SCOUT_SECTOR) {
        errno = EINVAL;
        return -1;
    }
    error = posix_memalign(&aligned, 4096, CHUNK);
    if (error) {
        errno = error;
        return -1;
    }
    bytes = aligned;
    for (offset = 0; offset < length;) {
        size_t n = length - offset > CHUNK ? CHUNK : (size_t)(length - offset);
        size_t zero_bytes = n;
        ssize_t got;
        do {
            got = read_at(context, bytes, n, (off_t)offset);
        } while (got < 0 && errno == EINTR);
        if (got != (ssize_t)n) {
            error = got < 0 ? errno : EIO;
            result = -1;
            break;
        }
        if (last_sector && length - offset == n) {
            zero_bytes -= SCOUT_SECTOR;
            if (memcmp(bytes + zero_bytes, last_sector, SCOUT_SECTOR)) {
                result = 0;
                break;
            }
        }
        if (memcmp(bytes, zeros, zero_bytes)) {
            result = 0;
            break;
        }
        offset += n;
    }
    free(aligned);
    if (result < 0)
        errno = error;
    return result;
}
