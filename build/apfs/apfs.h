#ifndef LINUXFS_APFS_H
#define LINUXFS_APFS_H
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

/* Single-use generator for one all-zero slice. Zero means success.
 * emit sends one aligned 4096-byte block per call, or (0, NULL, 0) to
 * flush. expected supplies the final image for arbitrary in-range reads. */
int apfs_build(uint64_t size, const char *label);
int apfs_emit(int (*callback)(void *, off_t, const void *, size_t), void *ctx);
int apfs_expected(uint64_t pos, void *out, size_t n);
#endif
