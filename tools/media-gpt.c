#include "media-gpt.h"

#include <string.h>

static uint32_t le32(const unsigned char *p)
{
	return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t le64(const unsigned char *p)
{
	return le32(p) | ((uint64_t)le32(p + 4) << 32);
}

static int header_valid(const unsigned char *p, uint64_t index, uint64_t other)
{
	uint32_t crc = ~0U;
	unsigned i, j;

	if (memcmp(p, "EFI PART", 8) || le32(p + 8) != 0x10000 || le32(p + 12) != 92 ||
	    le32(p + 20) || le64(p + 24) != index || le64(p + 32) != other) return 0;
	for (i = 0; i < 92; i++) {
		crc ^= (i < 16 || i >= 20) ? p[i] : 0;
		for (j = 0; j < 8; j++) crc = (crc >> 1) ^ ((crc & 1U) ? 0xedb88320U : 0U);
	}
	return ~crc == le32(p + 16);
}

int media_gpt_slice_usable(const unsigned char *head, const unsigned char *tail,
    uint32_t sector, uint64_t sectors, uint64_t offset, uint64_t length)
{
	uint32_t entries, stride;
	uint64_t first, last, bytes, table, primary, backup, start, len;

	if (sector < 512 || sector > 4096 || (sector & (sector - 1)) || sectors < 4 ||
	    !length || offset % sector || length % sector) return 0;
	if (!header_valid(head, 1, sectors - 1) || !header_valid(tail, sectors - 1, 1) ||
	    memcmp(head + 40, tail + 40, 32) || memcmp(head + 80, tail + 80, 12)) return 0;
	first = le64(head + 40);
	last = le64(head + 48);
	entries = le32(head + 80);
	stride = le32(head + 84);
	if (!entries || stride < 128 || (stride & 7)) return 0;
	bytes = (uint64_t)entries * stride;
	table = bytes / sector + (bytes % sector != 0);
	primary = le64(head + 72);
	backup = le64(tail + 72);
	if (primary < 2 || first < primary || table > first - primary || last < first ||
	    backup <= last || backup >= sectors - 1 || table > sectors - 1 - backup) return 0;
	start = offset / sector;
	len = length / sector;
	return start >= first && start <= last && len - 1 <= last - start;
}
