#include "media-gpt.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

static void put32(unsigned char *p, uint32_t v)
{
	unsigned i;
	for (i = 0; i < 4; i++) p[i] = (unsigned char)(v >> (i * 8));
}

/* Standard reflected IEEE CRC-32, independent test fixture builder. */
static void checksum(unsigned char *p)
{
	uint32_t crc = 0xffffffffU;
	size_t i, j;
	put32(p + 16, 0);
	for (i = 0; i < 92; i++) {
		crc ^= p[i];
		for (j = 0; j < 8; j++) crc = (crc >> 1) ^ ((crc & 1U) ? 0xedb88320U : 0U);
	}
	put32(p + 16, ~crc);
}

static void header(unsigned char *p, int backup)
{
	memset(p, 0, 512);
	memcpy(p, "EFI PART", 8);
	put32(p + 8, 0x10000);
	put32(p + 12, 92);
	put32(p + 24, backup ? 999 : 1);
	put32(p + 32, backup ? 1 : 999);
	put32(p + 40, 34);
	put32(p + 48, 966);
	p[56] = 0xfe;
	put32(p + 72, backup ? 967 : 2);
	put32(p + 80, 128);
	put32(p + 84, 128);
	checksum(p);
}

int main(void)
{
	unsigned char a[512], b[512];
	header(a, 0);
	header(b, 1);
	assert(media_gpt_slice_usable(a, b, 512, 1000, 34 * 512, 933 * 512));
	assert(!media_gpt_slice_usable(a, b, 512, 1000, 33 * 512, 512));
	assert(!media_gpt_slice_usable(a, b, 512, 1000, 966 * 512, 1024));
	assert(!media_gpt_slice_usable(a, b, 512, 1000, 34 * 512 + 1, 512));
	assert(!media_gpt_slice_usable(a, b, 512, 1000, 512, UINT64_MAX));
	a[16] ^= 1;
	assert(!media_gpt_slice_usable(a, b, 512, 1000, 34 * 512, 512));
	header(a, 0);
	put32(b + 72, 966);
	checksum(b);
	assert(!media_gpt_slice_usable(a, b, 512, 1000, 34 * 512, 512));
	header(b, 1);
	put32(b + 40, 35);
	checksum(b);
	assert(!media_gpt_slice_usable(a, b, 512, 1000, 34 * 512, 512));
	puts("8 GPT metadata boundary cases passed");
	return 0;
}
