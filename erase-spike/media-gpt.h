#ifndef LINUXFS_MEDIA_GPT_H
#define LINUXFS_MEDIA_GPT_H

#include <stdint.h>

/* Determine whether a verified live extent avoids both GPT metadata areas.
 * Each input points at a full logical sector. Does not validate GPT entries. */
int media_gpt_slice_usable(const unsigned char *head, const unsigned char *tail,
    uint32_t sector, uint64_t sectors, uint64_t offset, uint64_t length);

#endif
