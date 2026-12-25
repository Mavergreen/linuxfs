/* platform: host-agnostic -- edits a mkapfs image so that the root directory's inode gets a Finder-info
 *           xfield and APFS_INODE_HAS_FINDER_INFO, which linux-apfs-rw cannot write. Only for a small image whose
 *           filesystem tree is one root leaf node, 4096-byte blocks.
 * spec: Apple File System Reference (btree_node_phys_t, j_inode_val_t, xf_blob_t, Fletcher-64 object checksum);
 *       apfsprogs apfsck/inode.c:655-657 reads the xfield as 32 bytes (APFS_INO_EXT_TYPE_FINDER_INFO) */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define BS 4096
#define HDR 56
#define INFO 40
#define INODE_VAL 92
#define FINDER_INFO_XFIELD 7
#define HAS_FINDER_INFO 0x100
#define ROOT_INODE_KEY ((3ULL << 60) | 2)

static uint16_t g16(const uint8_t *p) { return p[0] | p[1] << 8; }
static uint32_t g32(const uint8_t *p) { return g16(p) | (uint32_t)g16(p + 2) << 16; }
static uint64_t g64(const uint8_t *p) { return g32(p) | (uint64_t)g32(p + 4) << 32; }
static void p16(uint8_t *p, uint16_t v) { p[0] = v; p[1] = v >> 8; }
static void p64(uint8_t *p, uint64_t v) { for (int i = 0; i < 8; i++) p[i] = v >> (8 * i); }

static uint64_t fletcher(const uint8_t *b)
{
	uint64_t s1 = 0, s2 = 0, c1, c2;

	for (int i = 8; i < BS; i += 4) {
		s1 = (s1 + g32(b + i)) % 0xffffffff;
		s2 = (s2 + s1) % 0xffffffff;
	}
	c1 = 0xffffffff - ((s1 + s2) % 0xffffffff);
	c2 = 0xffffffff - ((s1 + c1) % 0xffffffff);
	return c2 << 32 | c1;
}

int main(int argc, char **argv)
{
	static uint8_t b[BS], best[BS], nv[BS], vals[BS];
	long where = -1, off;
	uint64_t xid = 0;
	FILE *f;

	if (argc != 2) { fprintf(stderr, "usage: apfs-finder-xfield IMAGE\n"); return 2; }
	f = fopen(argv[1], "r+b");
	if (!f) { perror(argv[1]); return 1; }
	for (off = 0; fread(b, BS, 1, f) == 1; off += BS)
		if ((g32(b + 24) & 0xffff) == 2 && g32(b + 28) == 0xe && g16(b + 32) == 3 &&
		    fletcher(b) == g64(b) && g64(b + 16) >= xid) {
			xid = g64(b + 16); where = off; memcpy(best, b, BS);
		}
	if (where < 0) { fprintf(stderr, "apfs-finder-xfield: no filesystem tree root leaf\n"); return 1; }

	uint16_t nkeys = g32(best + 36), toff = g16(best + 40), tlen = g16(best + 42), foff = g16(best + 44);
	int kstart = HDR + toff + tlen, vend = BS - INFO, cur = 0, found = 0;
	uint8_t *toc = best + HDR + toff;

	for (int i = 0; i < nkeys; i++) {
		uint8_t *e = toc + 8 * i;
		uint16_t ko = g16(e), kl = g16(e + 2), vo = g16(e + 4), vl = g16(e + 6);
		const uint8_t *v = best + vend - vo;
		int len = vl;

		if (kl >= 8 && g64(best + kstart + ko) == ROOT_INODE_KEY) {
			const uint8_t *blob = v + INODE_VAL;
			uint16_t n = g16(blob), used = g16(blob + 2);

			if (vl < INODE_VAL + 4) { fprintf(stderr, "apfs-finder-xfield: root inode has no xfields\n"); return 1; }
			memcpy(nv, v, INODE_VAL);
			p64(nv + 0x30, g64(v + 0x30) | HAS_FINDER_INFO);
			p16(nv + INODE_VAL, n + 1);
			p16(nv + INODE_VAL + 2, used + 32);
			memcpy(nv + INODE_VAL + 4, blob + 4, 4 * n);
			nv[INODE_VAL + 4 + 4 * n] = FINDER_INFO_XFIELD;
			nv[INODE_VAL + 4 + 4 * n + 1] = 0;
			p16(nv + INODE_VAL + 4 + 4 * n + 2, 32);
			memcpy(nv + INODE_VAL + 8 + 4 * n, blob + 4 + 4 * n, used);
			memset(nv + INODE_VAL + 8 + 4 * n + used, 0, 32);
			memcpy(nv + INODE_VAL + 8 + 4 * n + used, "TEXTttxt", 8);
			v = nv; len = vl + 36; found = 1;
			if (g32(best + vend + 20) < (uint32_t)len)
				p16(best + vend + 20, len);
		}
		cur += len;
		if (vend - cur < kstart + foff) { fprintf(stderr, "apfs-finder-xfield: no room in the node\n"); return 1; }
		memcpy(vals + BS - cur, v, len);
		p16(e + 4, cur); p16(e + 6, len);
	}
	if (!found) { fprintf(stderr, "apfs-finder-xfield: no root inode in the node\n"); return 1; }
	memcpy(best + vend - cur, vals + BS - cur, cur);
	memset(best + kstart + foff, 0, vend - cur - (kstart + foff));
	p16(best + 46, vend - cur - (kstart + foff));
	p16(best + 52, 0xffff); p16(best + 54, 0);
	p64(best, fletcher(best));
	if (fseek(f, where, SEEK_SET) || fwrite(best, BS, 1, f) != 1 || fclose(f)) { perror(argv[1]); return 1; }
	printf("xfield %ld\n", where / BS);
	return 0;
}
