/*
 * linuxfs-probe (and linuxfs_probe_fd, for linuxfs-helper): names the filesystem on a device or image by its superblock, as lklfuse's type= spells it.
 * usage: linuxfs-probe PATH
 *        linuxfs-probe --uuid PATH
 *        linuxfs-probe --access TYPE FUSION FLAGS [ro] [readonly] [apfs-write] [before-login]
 *        linuxfs-probe --groups
 *        linuxfs-probe --mounts
 *        linuxfs-probe --mount-at PATH [SECONDS]
 *        linuxfs-probe --unmount ID PATH [force]
 * Prints "TYPE<TAB>LABEL" (the label empty where none is read), then a tab and the Fusion role, and a tab and the flags
 * (probe.h), when there are any; exits 0; prints "unknown" and exits 1 when no superblock it knows is there; exits 2 when
 * PATH cannot be read. Reads at most the first 68 KiB, and what an APFS or NTFS volume's name and flags (NTFS's: its journal's restart pages) need beyond it.
 * --access prints how a volume the probe described so (its third and fourth fields, "" when absent) mounts, by
 * fsrules_access, with the request (ro) and preferences (readonly: ReadOnly; apfs-write: APFSWrite) the words name:
 * "rw", "ro REASON" or "refuse REASON"; exits 2 on misuse. It is the CLI's way to the root mount program's rule.
 * --uuid prints the filesystem's UUID as linuxfs_probe_uuid gives it (what the bundles' util -k tells DiskArbitration)
 * and exits 0; exits 1, printing nothing, when there is none.
 * --groups prints the process's own groups (its credential's, which macFUSE judges allow_root by), decimal, space-separated, on
 * one line, and exits 0. On Darwin through the kernel's getgroups (_getgroups), never getgroups$DARWIN_EXTSN, which asks the
 * directory for the user's groups, as id -G prints them: a process DiskArbitration starts has not the user's groups.
 * --mounts (Darwin) prints the mount table, a line a mount, the last on top: ID<TAB>SOURCE<TAB>MOUNTPOINT<TAB>TYPE<TAB>rw|ro<TAB>UID. The
 * ID is the filesystem's (f_fsid), which no other mount has while this one is up, and UID its owner's. It asks no filesystem. MOUNTPOINT is
 * where it was mounted, which may lead elsewhere since; a tab or newline in it is printed as ?.
 * --mount-at prints that line for the mount PATH is the mount point of, and exits 0; prints nothing and exits 1 when it is none's; exits 2 when
 * the table cannot be read. When PATH's filesystem does not answer within SECONDS (2) it exits 3, and when it denies this user and several mounts
 * have PATH for a name, 4: then the line, if any, is of the topmost mount with that very name. (Denied, with one such mount: that line, and 0.)
 * --unmount unmounts the mount whose ID is ID if PATH leads to its root now, and nothing else; exits 0, or 1 saying why.
 */
#include "probe.h"
#include "fsrules.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/param.h>
#ifdef __APPLE__
#include <sys/mount.h>
#endif
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#define SPAN (0x10000 + 0x1000)

static unsigned char buf[SPAN];
static size_t have;
static int probe_fd = -1;	/* for the reads beyond SPAN that an APFS or NTFS volume needs */
static size_t uuid_off;		/* where the 16 UUID bytes sit in buf, or 0 when the filesystem has none */
static char extra[64];		/* a third field: an APFS Fusion device's role and container */
static char vflags[32];		/* a fourth: "encrypted", "nocase", "rdonly", "dirty", "inuse", "badlog" */
static int dirty_known;		/* whether an NTFS volume's flags were read */

const char *linuxfs_probe_extra(void)
{
	return extra;
}

const char *linuxfs_probe_flags(void)
{
	return vflags;
}

int linuxfs_probe_dirty_known(void)
{
	return dirty_known;
}

int linuxfs_probe_line(char *out, size_t len, const char *type, const char *label)
{
	int n;

	if (*vflags)
		n = snprintf(out, len, "%s\t%s\t%s\t%s", type, label, extra, vflags);
	else if (*extra)
		n = snprintf(out, len, "%s\t%s\t%s", type, label, extra);
	else
		n = snprintf(out, len, "%s\t%s", type, label);
	return n < 0 || (size_t)n >= len ? -1 : 0;
}


static int has(size_t off, size_t len)
{
	return off + len <= have;
}

static int is(size_t off, const char *magic, size_t len)
{
	return has(off, len) && memcmp(buf + off, magic, len) == 0;
}

static unsigned le16(size_t off)
{
	return buf[off] | buf[off + 1] << 8;
}

static uint32_t le32(size_t off)
{
	return (uint32_t)le16(off) | (uint32_t)le16(off + 2) << 16;
}

/* The length of the UTF-8 sequence at P (at most LEN bytes), or 0 if it is not one. */
static size_t utf8_len(const unsigned char *p, size_t len)
{
	size_t n, i;
	uint32_t c;

	if (p[0] < 0x80)
		return 1;
	if (p[0] >= 0xc2 && p[0] <= 0xdf)
		n = 2, c = p[0] & 0x1f;
	else if (p[0] >= 0xe0 && p[0] <= 0xef)
		n = 3, c = p[0] & 0x0f;
	else if (p[0] >= 0xf0 && p[0] <= 0xf4)
		n = 4, c = p[0] & 0x07;
	else
		return 0;
	if (n > len)
		return 0;
	for (i = 1; i < n; i++) {
		if ((p[i] & 0xc0) != 0x80)
			return 0;
		c = c << 6 | (p[i] & 0x3f);
	}
	if ((n == 3 && c < 0x800) || (n == 4 && (c < 0x10000 || c > 0x10ffff)) || (c >= 0xd800 && c <= 0xdfff))
		return 0;
	return n;
}

/* Appends code point C to OUT as UTF-8, if it fits whole. */
static void put_utf8(uint32_t c, char *out, size_t *n, size_t outlen)
{
	unsigned char b[4];
	size_t k;

	if (c < 0x20 || c == 0x7f || (c >= 0xd800 && c <= 0xdfff) || c > 0x10ffff)
		c = '?';
	if (c < 0x80)
		b[0] = c, k = 1;
	else if (c < 0x800)
		b[0] = 0xc0 | c >> 6, b[1] = 0x80 | (c & 0x3f), k = 2;
	else if (c < 0x10000)
		b[0] = 0xe0 | c >> 12, b[1] = 0x80 | (c >> 6 & 0x3f), b[2] = 0x80 | (c & 0x3f), k = 3;
	else
		b[0] = 0xf0 | c >> 18, b[1] = 0x80 | (c >> 12 & 0x3f), b[2] = 0x80 | (c >> 6 & 0x3f), b[3] = 0x80 | (c & 0x3f), k = 4;
	if (*n + k < outlen) {
		memcpy(out + *n, b, k);
		*n += k;
	}
}

static void trim(char *out, size_t n)
{
	while (n > 0 && out[n - 1] == ' ')
		n--;
	out[n] = '\0';
}

/* A label stored as bytes (UTF-8 by convention): NUL- or space-padded; a byte that does not begin a whole UTF-8
 * sequence, or a control character, becomes '?', and a sequence that does not fit is left out whole. */
static void label_bytes(const unsigned char *p, size_t len, char *out, size_t outlen)
{
	size_t i = 0, n = 0, k;

	while (i < len && p[i]) {
		k = utf8_len(p + i, len - i);
		if (k == 0 || (k == 1 && (p[i] < 0x20 || p[i] == 0x7f))) {
			put_utf8('?', out, &n, outlen);
			i++;
			continue;
		}
		if (n + k < outlen) {
			memcpy(out + n, p + i, k);
			n += k;
		}
		i += k;
	}
	trim(out, n);
}

/* A label stored as UTF-16LE (NTFS, exFAT, f2fs): UNITS code units at most, ending at a NUL. */
static void label_utf16(const unsigned char *p, size_t units, char *out, size_t outlen)
{
	size_t i, n = 0;

	for (i = 0; i < units; i++) {
		uint32_t c = p[2 * i] | p[2 * i + 1] << 8;

		if (c == 0)
			break;
		if (c >= 0xd800 && c <= 0xdbff && i + 1 < units) {
			uint32_t d = p[2 * i + 2] | p[2 * i + 3] << 8;

			if (d >= 0xdc00 && d <= 0xdfff) {
				c = 0x10000 + ((c - 0xd800) << 10) + (d - 0xdc00);
				i++;
			}
		}
		put_utf8(c, out, &n, outlen);
	}
	trim(out, n);
}

/* A fixed-size label field in the first SPAN bytes. */
static void label(size_t off, size_t len, char *out, size_t outlen)
{
	if (!has(off, len))
		len = have > off ? have - off : 0;
	label_bytes(buf + off, len, out, outlen);
}

static uint64_t get64(const unsigned char *b, size_t off)
{
	uint64_t v = 0;

	for (int i = 7; i >= 0; i--)
		v = v << 8 | b[off + i];
	return v;
}

static uint32_t get32(const unsigned char *b, size_t off)
{
	return (uint32_t)b[off] | (uint32_t)b[off + 1] << 8 | (uint32_t)b[off + 2] << 16 | (uint32_t)b[off + 3] << 24;
}

volatile sig_atomic_t *linuxfs_probe_stop;

static int read_at(unsigned char *b, size_t len, uint64_t off)
{
	ssize_t r;

	do
		r = probe_fd < 0 ? -1 : pread(probe_fd, b, len, (off_t)off);
	while (r < 0 && probe_fd >= 0 && errno == EINTR && !(linuxfs_probe_stop && *linuxfs_probe_stop));
	return r == (ssize_t)len ? 0 : -1;
}

static int read_block(unsigned char *b, uint32_t bs, uint64_t n)
{
	return read_at(b, bs, n * bs);
}

static unsigned get16(const unsigned char *b, size_t off)
{
	return b[off] | b[off + 1] << 8;
}

static void add_flag(const char *word)
{
	size_t n = strlen(vflags);

	snprintf(vflags + n, sizeof vflags - n, "%s%s", n ? " " : "", word);
}

/* Undoes the update sequence of the NTFS record R, LEN bytes: its offset is at 4, its count at 6, and it holds the last two bytes of each
 * 512, whatever the sector size. 0; 1 when a 512 did not end in the sequence's number (a torn write); -1 when it does not fit R */
static int ntfs_fixup(unsigned char *r, uint32_t len)
{
	size_t uo = get16(r, 4), uc = get16(r, 6), i;
	int torn = 0;

	if (uc != len / 512 + 1 || uo + 2 * uc > 510)
		return -1;
	for (i = 1; i < uc; i++) {
		torn |= memcmp(r + i * 512 - 2, r + uo, 2) != 0;
		memcpy(r + i * 512 - 2, r + uo + 2 * i, 2);
	}
	return torn;
}

/*
 * NTFS's MFT record N, one of the first (they are in the MFT's first extent), its update sequence undone, in malloc'd memory of *RS bytes;
 * NULL when it cannot be read or is no record. The boot sector gives bytes per sector (0x0b), sectors per cluster (0x0d: above
 * 0x80, 2^-n of them), the MFT's first cluster (0x30) and the record size (0x40: clusters, or 2^-n bytes when negative).
 */
static unsigned char *ntfs_record(unsigned n, uint32_t *rs, uint32_t *cluster, int *torn)
{
	uint32_t bps = le16(0x0b), spc = buf[0x0d];
	int8_t cpr = (int8_t)buf[0x40];
	unsigned char *r;

	if (spc > 0x80)
		spc = spc >= 0xf4 ? 1u << (256 - spc) : 0;
	if (bps < 256 || bps > 4096 || (bps & (bps - 1)) || !spc)
		return NULL;
	*cluster = spc * bps;
	*rs = cpr < 0 ? (cpr < -16 ? 0 : 1u << -cpr) : *cluster > 65536 ? 0 : (uint32_t)cpr * *cluster;
	if (*rs < 512 || *rs > 65536 || !(r = malloc(*rs)))
		return NULL;
	if (read_at(r, *rs, get64(buf, 0x30) * *cluster + (uint64_t)n * *rs) < 0 || memcmp(r, "FILE", 4) != 0 ||
	    (*torn = ntfs_fixup(r, *rs)) < 0) {
		free(r);
		return NULL;
	}
	return r;
}

/* $LogFile's data: SIZE bytes, INIT of them written, in the clusters the runs RL (to END) name */
struct ntfs_log {
	uint64_t size, init;
	uint32_t cluster;
	const unsigned char *rl, *end;
};

/* The 4096 bytes at OFF, a multiple of 4096, of the log: 0, or -1 */
static int log_read(const struct ntfs_log *l, unsigned char *out, uint64_t off)
{
	uint64_t pos = off, stop = off + 4096;

	if (stop > l->size)
		return -1;
	while (pos < stop && pos < l->init) {
		const unsigned char *p = l->rl;
		uint64_t vcn = 0, lcn = 0, len = 0, at, n;
		unsigned nl, no, i;

		for (;; vcn += len) {	/* the run pos is in: its length, then its start as a signed step from the last one's */
			if (p >= l->end || !*p)
				return -1;
			nl = *p & 15, no = *p >> 4, p++;
			if (nl < 1 || nl > 6 || no > 6 || (size_t)(l->end - p) < nl + no)
				return -1;
			for (i = nl, len = 0; i-- > 0;)
				len = len << 8 | p[i];
			for (i = no, at = no && p[nl + no - 1] & 0x80 ? ~(uint64_t)0 : 0; i-- > 0;)
				at = at << 8 | p[nl + i];
			lcn += at;
			p += nl + no;
			if (!len || vcn + len > (uint64_t)1 << 36)	/* far past NTFS's most, and no product below overflows */
				return -1;
			if (pos / l->cluster < vcn + len)
				break;
		}
		if (!no || lcn >> 36)	/* a hole; before the volume's start, or past any */
			return -1;
		n = (vcn + len) * l->cluster - pos;
		if (n > stop - pos)
			n = stop - pos;
		if (read_at(out + (pos - off), (size_t)n, lcn * l->cluster + (pos - vcn * l->cluster)) < 0)
			return -1;
		pos += n;
	}
	pos = l->init > off ? l->init : off;
	if (pos < stop)
		memset(out + (pos - off), 0, (size_t)(stop - pos));
	return 0;
}

enum { LOG_EMPTY, LOG_NONE, LOG_RECORDS, LOG_DAMAGED, LOG_V1, LOG_V2 };	/* what log_page finds */

/*
 * What is at POS in the log, where a page may begin: nothing yet (0xffffffff), neither that nor a page it knows, a page of log records, or a
 * restart page: damaged, or whole and of version 1.1 or 2.0, with its page size and its LSN. "Whole" is as ntfs-3g's
 * ntfs_check_and_load_restart_page has it, but that a torn page is never whole. -1 when it cannot be read.
 */
static int log_page(const struct ntfs_log *l, uint64_t pos, uint32_t *page, int64_t *lsn)
{
	static unsigned char b[65536];
	uint32_t sys, lps, ra, ca, ra_len, clients, uo, uc, i, k, bits;
	uint64_t v;
	int chkd, v2;

	if (log_read(l, b, pos & ~(uint64_t)4095) < 0)
		return -1;
	memmove(b, b + (pos & 4095), 4096 - (pos & 4095));
	if (get32(b, 0) == 0xffffffff)
		return LOG_EMPTY;
	if (memcmp(b, "RCRD", 4) == 0)
		return LOG_RECORDS;
	chkd = memcmp(b, "CHKD", 4) == 0;
	if (!chkd && memcmp(b, "RSTR", 4) != 0)
		return LOG_NONE;
	/* the header, within the first 512 bytes */
	sys = get32(b, 0x10), lps = get32(b, 0x14), ra = get16(b, 0x18), uo = get16(b, 4), uc = get16(b, 6);
	if (sys < 512 || sys > sizeof b || (sys & (sys - 1)) || lps < 512 || (lps & (lps - 1)) || (pos && pos != sys))
		return LOG_DAMAGED;
	v2 = get16(b, 0x1c) == 2 && get16(b, 0x1a) == 0;
	if (!v2 && !(get16(b, 0x1c) == 1 && get16(b, 0x1a) == 1))
		return LOG_DAMAGED;
	if (chkd && !uc)	/* chkdsk's may have no update sequence */
		uo = 0x1e;
	else if (uc != sys / 512 + 1 || uo < 0x1e || uo + 2 * uc > 510)
		return LOG_DAMAGED;
	if ((ra & 7) || ra < uo + 2 * uc || ra + 48 > 510 || (!chkd && get64(b, 8)))
		return LOG_DAMAGED;
	for (i = 4096; i < sys; i += 4096)
		if (log_read(l, b + i, pos + i) < 0)
			return -1;
	if (uc && ntfs_fixup(b, sys) != 0)
		return LOG_DAMAGED;
	/* the restart area */
	clients = get16(b, ra + 8), ra_len = get16(b, ra + 20), ca = get16(b, ra + 22);
	if ((ca & 7) || ra + ca > 510 || ca + clients * 160 > ra_len || ra + ra_len > sys)
		return LOG_DAMAGED;
	for (v = get64(b, ra + 24), bits = 0; v; v >>= 1)
		bits++;
	if (get32(b, ra + 16) != 67 - bits || (get16(b, ra + 36) & 7) || (get16(b, ra + 38) & 7))
		return LOG_DAMAGED;
	/* its lists of clients, free and in use: in the array, and no longer than it */
	for (k = 0; k < 2; k++)
		if (get16(b, ra + 10 + 2 * k) != 0xffff && get16(b, ra + 10 + 2 * k) >= clients)
			return LOG_DAMAGED;
	if (!chkd && get16(b, ra + 12) != 0xffff)
		for (k = 0, bits = clients; k < 2; k++) {
			int first = 1;

			for (i = get16(b, ra + 10 + 2 * k); i != 0xffff; i = get16(b, ra + ca + i * 160 + 18), first = 0)
				if (!bits-- || i >= clients || (first && get16(b, ra + ca + i * 160 + 16) != 0xffff))
					return LOG_DAMAGED;
		}
	*page = sys;
	*lsn = (int64_t)get64(b, chkd ? 8 : ra);
	return v2 ? LOG_V2 : LOG_V1;
}

/*
 * Whether Windows let go of an NTFS volume, by the restart pages of its journal, $LogFile (MFT record 2), judged as ntfs-3g's
 * ntfs_volume_check_logfile does (ntfs_check_logfile, logfile.c): the newer of the two pages counts, and version 2.0 there means that
 * Windows 8 or later has the volume mounted, or keeps its metadata for when it wakes. Adds "inuse" for that; "badlog" when the journal
 * cannot be read, or is not empty and has not two whole restart pages, of version 1.1 or 2.0 (ntfs-3g makes do with one); nothing when both
 * are whole and the newer is 1.1, or the journal is empty, as mkntfs, ntfs3 and ntfs-3g leave it. On a tie of LSNs 2.0 wins. Everything read is
 * bounded: a restart page, at most 64 KiB, at 0 and at its own size, or else 4 KiB at each power of 2.
 */
static void ntfs_log(void)
{
	struct ntfs_log l;
	uint32_t rs, page = 0, page2 = 0, a;
	int64_t lsn = 0, lsn2 = 0;
	int torn, one, two, found = 0;
	uint64_t pos;
	unsigned char *r = ntfs_record(2, &rs, &l.cluster, &torn);

	if (!r)
		goto bad;
	if (torn || !(get16(r, 0x16) & 1))
		goto bad;
	for (a = get16(r, 0x14); a + 24 <= rs; a += get32(r, a + 4)) {
		uint32_t type = get32(r, a), len = get32(r, a + 4);

		if (type == 0xffffffff || len < 24 || len > rs - a)
			break;
		if (type == 0x20)	/* an attribute list, which ntfs3 does not take here either */
			goto bad;
		if (type != 0x80 || r[a + 9])
			continue;
		/* $DATA: not resident, from its first cluster; not compressed, encrypted or sparse */
		if (!r[a + 8] || len < 0x40 || get64(r, a + 0x10) || (get16(r, a + 0x0c) & 0xc0ff) || get16(r, a + 0x20) >= len)
			goto bad;
		l.size = get64(r, a + 0x30), l.init = get64(r, a + 0x38);
		l.rl = r + a + get16(r, a + 0x20), l.end = r + a + len;
		found = 1;
		break;
	}
	if (!found)
		goto bad;
	if (l.size > (uint64_t)1 << 32)
		l.size = (uint64_t)1 << 32;
	l.size &= ~(uint64_t)4095;
	if (l.size < 50 * 4096)
		goto bad;
	one = log_page(&l, 0, &page, &lsn);
	if (one == LOG_V1 || one == LOG_V2)
		two = log_page(&l, page, &page2, &lsn2);
	else
		for (pos = 512, two = one; pos < l.size; pos *= 2) {	/* an empty journal is empty at each; else a second page may still say 2.0 */
			int t = log_page(&l, pos, &page2, &lsn2);

			if (t != LOG_EMPTY)
				two = t;
			if (t < 0 || t == LOG_RECORDS || t == LOG_V1 || t == LOG_V2 || (t != LOG_EMPTY && one == LOG_EMPTY))
				break;
		}
	if (one == LOG_EMPTY && two == LOG_EMPTY)
		goto done;
	if ((one == LOG_V2 && (two != LOG_V1 || lsn >= lsn2)) || (two == LOG_V2 && (one != LOG_V1 || lsn2 >= lsn)))
		add_flag("inuse");
	else if ((one != LOG_V1 && one != LOG_V2) || (two != LOG_V1 && two != LOG_V2))
		goto bad;
done:
	free(r);
	return;
bad:
	add_flag("badlog");
	free(r);
}

/*
 * NTFS's volume name: the $VOLUME_NAME attribute (0x60, resident, UTF-16LE) of MFT record 3 ($Volume). Attributes start at 0x14
 * and end at type 0xffffffff.
 */
static void ntfs_label(char *out, size_t outlen)
{
	uint32_t rs, cluster;
	int torn;
	unsigned char *r;
	size_t a;

	out[0] = '\0';
	r = ntfs_record(3, &rs, &cluster, &torn);
	if (!r)
		return;
	for (a = r[0x14] | r[0x15] << 8; a + 24 <= rs;) {
		uint32_t type = get32(r, a), len = get32(r, a + 4);

		if (type == 0xffffffff || len < 24 || a + len > rs)
			break;
		if (type == 0x60 && r[a + 8] == 0) {
			uint32_t vl = get32(r, a + 0x10);
			size_t vo = r[a + 0x14] | r[a + 0x15] << 8;

			if (vo + vl <= len)
				label_utf16(r + a + vo, vl / 2, out, outlen);
		}
		/* $VOLUME_INFORMATION (resident): its flags at 10 in the value; VOLUME_IS_DIRTY is 1, what ntfs3 refuses to write */
		if (type == 0x70 && r[a + 8] == 0) {
			uint32_t vl = get32(r, a + 0x10);
			size_t vo = r[a + 0x14] | r[a + 0x15] << 8;

			if (vl >= 12 && vo + 12 <= len) {
				dirty_known = 1;
				if (r[a + vo + 10] & 1)
					add_flag("dirty");
			}
		}
		a += len;
	}
	free(r);
}

/*
 * exFAT's volume label: the root directory's entry of type 0x83 (character count at 1, UTF-16LE name at 2, up to
 * 11 units). The boot sector gives the sector and cluster shifts (108, 109), the cluster heap's first sector (88)
 * and the root directory's first cluster (96); the label is looked for in that first cluster.
 */
static void exfat_label(char *out, size_t outlen)
{
	unsigned bss = buf[108], spcs = buf[109];
	uint64_t heap = le32(88), root = le32(96), cs;
	unsigned char *c;
	size_t e;

	out[0] = '\0';
	if (bss < 9 || bss > 12 || spcs > 25 - bss || root < 2)
		return;
	cs = (uint64_t)1 << (bss + spcs);
	if (cs > 1 << 20)
		cs = 1 << 20;	/* the label sits near the start; no need to read a huge cluster whole */
	if (!(c = malloc(cs)))
		return;
	if (read_at(c, cs, (heap << bss) + ((root - 2) << (bss + spcs))) == 0)
		for (e = 0; e + 32 <= cs && c[e]; e += 32)
			if (c[e] == 0x83) {
				label_utf16(c + e + 2, c[e + 1] > 11 ? 11 : c[e + 1], out, outlen);
				break;
			}
	free(c);
}

/* An APFS object whose Fletcher-64 checksum (o_cksum at 0, over the rest of the block) holds and whose o_type (at 24, its low 16 bits)
 * is TYPE, or any type when TYPE is 0 */
static int apfs_object(const unsigned char *b, uint32_t bs, unsigned type)
{
	uint64_t s1 = 0, s2 = 0, lo, hi;
	size_t i;

	for (i = 8; i + 4 <= bs; i += 4) {
		s1 = (s1 + get32(b, i)) % 0xffffffffu;
		s2 = (s2 + s1) % 0xffffffffu;
	}
	lo = 0xffffffffu - (s1 + s2) % 0xffffffffu;
	hi = 0xffffffffu - (s1 + lo) % 0xffffffffu;
	return get64(b, 0) == (lo | hi << 32) && (!type || (get32(b, 24) & 0xffff) == type);
}

/* The most checkpoint descriptors read, in bytes: mkapfs, whose counts follow newfs_apfs's, makes at most 280 blocks of 4 KiB (1.1 MiB;
 * apfsprogs mkapfs/mkapfs.h cpoint_desc_blocks), and macOS made 20 for tests/fixtures/apfs/enc.img's 1200 MiB */
#define APFS_DESC_MAX (8u << 20)

/*
 * The container superblock in force: the newest (highest o_xid at 16) valid one in the checkpoint descriptor area
 * (nx_xp_desc_blocks at 104, nx_xp_desc_base at 112), else block 0's. Block 0 is only a copy: linux-apfs-rw leaves it
 * as it was (measured on a USB stick written by run 51805524707's lklfuse: block 0 at xid 1 named omap block 5700, by
 * then reused for file data; the live checkpoint was xid 16, omap 1933312). An area whose nx_xp_desc_blocks has its high
 * bit set is a B-tree, not contiguous blocks, and is not read; nor is one over APFS_DESC_MAX. Into NX (BS bytes); 0, or -1 when there is none.
 */
static int apfs_nx(unsigned char *nx, uint32_t bs)
{
	uint32_t n = le32(104), i;
	uint64_t base = get64(buf, 112), xid = 0;
	unsigned char *b = malloc(bs);
	int found = 0;

	if (b && !(n & 0x80000000u) && n <= APFS_DESC_MAX / bs)
		for (i = 0; i < n; i++)
			if (read_block(b, bs, base + i) == 0 && memcmp(b + 32, "NXSB", 4) == 0 && get32(b, 36) == bs &&
			    apfs_object(b, bs, 1) && get64(b, 16) > xid) {
				xid = get64(b, 16);
				memcpy(nx, b, bs);
				found = 1;
			}
	free(b);
	return found ? 0 : read_block(nx, bs, 0);
}

/*
 * APFS volume 0's name: the container's object map (a B-tree of virtual oid -> physical block) gives the block of
 * the volume superblock, which holds the name and whether the volume is encrypted. Apple's "Apple File System Reference" layouts: nx_superblock_t
 * (nx_block_size at 36, nx_omap_oid at 160, nx_fs_oid[] at 184; apfs_nx says which), omap_phys_t (type 0xb, om_tree_oid at 48),
 * btree_node_phys_t (type 2 or 3, flags at 32, level at 34, nkeys at 36, table space at 40, entries from 56; a root node keeps a
 * 40-byte btree_info_t at its end), omap keys {oid, xid} and values {flags, size, paddr}, apfs_superblock_t (type 0xd, "APSB"
 * at 32, apfs_incompatible_features at 56, whose APFS_INCOMPAT_CASE_INSENSITIVE (1) set makes the whole volume
 * case-insensitive (the flag "nocase"), apfs_fs_flags at 264, whose APFS_FS_UNENCRYPTED (1)
 * clear is what linux-apfs-rw asks a password for, apfs_volname at 704). The mapping taken is the newest no newer than the
 * container superblock's xid. Every object read must pass apfs_object. Leaves the label empty, and the flags, on anything
 * unexpected.
 */
static void apfs_label(char *out, size_t outlen)
{
	uint32_t bs = le32(36);
	uint64_t want, nxid, node, best, bestx;
	unsigned char *b, *nx = NULL;
	int depth;

	out[0] = '\0';
	if (probe_fd < 0 || bs < 4096 || bs > 65536 || (bs & (bs - 1)) || !(b = malloc(bs)))
		return;
	if (!(nx = malloc(bs)) || apfs_nx(nx, bs) < 0)
		goto done;
	want = get64(nx, 184);
	nxid = get64(nx, 16);
	if (!want || read_block(b, bs, get64(nx, 160)) < 0 || !apfs_object(b, bs, 0xb))
		goto done;
	node = get64(b, 48);
	for (depth = 0; depth < 8; depth++) {
		unsigned flags, level, toff, tlen, nkeys, i, type;
		size_t keys, vend;

		if (read_block(b, bs, node) < 0 || !apfs_object(b, bs, 0))
			goto done;
		type = get32(b, 24) & 0xffff;
		flags = b[32] | b[33] << 8;
		level = b[34] | b[35] << 8;
		nkeys = get32(b, 36);
		toff = b[40] | b[41] << 8;
		tlen = b[42] | b[43] << 8;
		if ((type != 2 && type != 3) || !(flags & 4) || 56 + toff + tlen > bs || nkeys > tlen / 4)
			goto done;	/* omap trees use fixed-size keys and values */
		keys = 56 + toff + tlen;
		vend = (flags & 1) ? bs - 40 : bs;
		best = bestx = 0;
		for (i = 0; i < nkeys; i++) {
			size_t e = 56 + toff + 4 * i;
			size_t k = keys + (b[e] | b[e + 1] << 8), back = b[e + 2] | b[e + 3] << 8, v;
			uint64_t oid, kx;

			if (back > vend)
				goto done;
			v = vend - back;
			if (k + 16 > bs || v + 16 > bs || v < keys)
				goto done;
			oid = get64(b, k);
			kx = get64(b, k + 8);
			if (level == 0 && oid == want && kx <= nxid && kx >= bestx) {
				best = get64(b, v + 8);
				bestx = kx;
			} else if (level > 0 && (oid < want || (oid == want && kx <= nxid)))
				best = get64(b, v);		/* the child that may hold it */
		}
		if (!best)
			goto done;
		if (level == 0) {
			if (read_block(b, bs, best) == 0 && memcmp(b + 32, "APSB", 4) == 0 && apfs_object(b, bs, 0xd)) {
				int enc = !(b[264] & 1), nocase = b[56] & 1;
				/* spec: linux-apfs-rw super.c apfs_check_vol_features, apfs_check_nx_features -- what it refuses to
				 *       mount read-write: dataless snapshots (0x2), a sealed volume (0x20), and any read-only-compatible
				 *       feature of the volume (offset 48) or of the container (56), of which it knows none */
				int rdonly = (get64(b, 56) & 0x22) || get64(b, 48) || get64(nx, 56);

				label_bytes(b + 704, 256, out, outlen);
				snprintf(vflags, sizeof vflags, "%s%s%s%s%s", enc ? "encrypted" : "", enc && nocase ? " " : "",
					 nocase ? "nocase" : "", rdonly && (enc || nocase) ? " " : "", rdonly ? "rdonly" : "");
			}
			goto done;
		}
		node = best;
	}
done:
	free(nx);
	free(b);
}

static const char *probe(char *lab, size_t lablen)
{
	lab[0] = '\0';
	uuid_off = 0;
	/* APFS: a container (10.9 has no driver for it; linux-apfs-rw reads it), named by its first volume */
	if (has(0, 4096) && is(32, "NXSB", 4)) {
		/* nx_fusion_uuid (0x500): zero unless Fusion; the second device's has its lowest bit set */
		static const unsigned char zero[16];

		if (memcmp(buf + 0x500, zero, 16) != 0) {
			int tier2 = buf[0x50f] & 1;
			int n = snprintf(extra, sizeof(extra), "fusion-%s ", tier2 ? "tier2" : "main");

			for (int i = 0; i < 16; i++)
				n += snprintf(extra + n, sizeof(extra) - n, "%02x", i == 15 ? buf[0x500 + i] & 0xfe : buf[0x500 + i]);
			if (tier2)
				return "apfs";	/* its blocks are the main device's container's: no volume to name here */
		}
		uuid_off = 72;		/* nx_uuid */
		apfs_label(lab, lablen);
		return "apfs";
	}
	/* the Mac's own, whatever else the bytes suggest: HFS+/HFSX header */
	if (has(1024, 2) && (is(1024, "H+", 2) || is(1024, "HX", 2)))
		return NULL;
	/* ext: the magic, and superblock fields every ext2/3/4 has (block size 1-64 KiB, inodes per group,
	 * revision 0 or 1), so a stray 0xEF53 is not enough */
	if (has(1024, 1024) && le16(1024 + 56) == 0xEF53 && le32(1024 + 24) <= 6 && le32(1024 + 40) != 0 &&
	    le32(1024 + 76) <= 1) {
		uuid_off = 1024 + 0x68;	/* s_uuid */
		label(1024 + 120, 16, lab, lablen);
		return "ext4";
	}
	if (has(0x10000, 4096) && is(0x10040, "_BHRfS_M", 8)) {
		uuid_off = 0x10020;	/* fsid */
		label(0x1012b, 256, lab, lablen);
		return "btrfs";
	}
	if (has(0, 512) && is(0, "XFSB", 4)) {
		uuid_off = 32;		/* sb_uuid */
		label(108, 12, lab, lablen);
		return "xfs";
	}
	if (is(3, "NTFS    ", 8) && has(0, 512)) {
		ntfs_label(lab, lablen);
		ntfs_log();
		return "ntfs3";
	}
	if (is(3, "EXFAT   ", 8) && has(0, 512)) {
		exfat_label(lab, lablen);
		return "exfat";
	}
	/* f2fs: uuid at 108 and volume_name, 512 UTF-16LE units, at 124 in the superblock (f2fs_super_block, include/linux/f2fs_fs.h) */
	if (has(1024, 2048) && le32(1024) == 0xF2F52010) {
		uuid_off = 1024 + 108;	/* uuid, just before volume_name */
		label_utf16(buf + 1024 + 124, 512, lab, lablen);
		return "f2fs";
	}
	if (has(0, 512) && buf[510] == 0x55 && buf[511] == 0xAA) {
		if (is(0x52, "FAT32   ", 8)) {
			label(0x47, 11, lab, lablen);
			return "vfat";
		}
		if (is(0x36, "FAT1", 4)) {
			label(0x2b, 11, lab, lablen);
			return "vfat";
		}
	}
	return NULL;
}

const char *linuxfs_probe_fd(int fd, char *lab, size_t lablen, int *err)
{
	const char *type;
	ssize_t r;

	have = 0;
	uuid_off = 0;
	*err = 0;
	extra[0] = '\0';
	vflags[0] = '\0';
	dirty_known = 0;
	while (have < SPAN) {
		r = pread(fd, buf + have, SPAN - have, have);
		if (r < 0 && errno == EINTR && !(linuxfs_probe_stop && *linuxfs_probe_stop))
			continue;
		if (r < 0) {
			*err = errno;
			return NULL;
		}
		if (r == 0)
			break;
		have += r;
	}
	probe_fd = fd;
	type = probe(lab, lablen);
	probe_fd = -1;
	if (type && strcmp(lab, "NO NAME") == 0)
		lab[0] = '\0';
	return type;
}

int linuxfs_probe_uuid(char *out, size_t outlen)
{
	static const char hex[] = "0123456789ABCDEF";
	static const unsigned char zero[16];
	size_t i, n = 0;

	/* has() is defence in depth: each type's own check already covers its UUID */
	if (!uuid_off || !has(uuid_off, 16) || outlen < 37 || memcmp(buf + uuid_off, zero, 16) == 0)
		return -1;
	for (i = 0; i < 16; i++) {
		if (i == 4 || i == 6 || i == 8 || i == 10)
			out[n++] = '-';
		out[n++] = hex[buf[uuid_off + i] >> 4];
		out[n++] = hex[buf[uuid_off + i] & 15];
	}
	out[n] = '\0';
	return 0;
}

#ifndef LINUXFS_PROBE_NO_MAIN
#ifdef __APPLE__
/* the kernel's getgroups(2): the process's credential, at most NGROUPS (16) groups; the SDK's getgroups is getgroups$DARWIN_EXTSN */
int kernel_getgroups(int, gid_t *) __asm("_getgroups");
#else
#define kernel_getgroups getgroups
#endif

static int print_groups(void)
{
	gid_t g[64];
	int i, n = kernel_getgroups((int)(sizeof g / sizeof g[0]), g);

	if (n < 0) {
		fprintf(stderr, "linuxfs-probe: getgroups: %s\n", strerror(errno));
		return 2;
	}
	for (i = 0; i < n; i++)
		printf("%s%lu", i ? " " : "", (unsigned long)g[i]);
	printf("\n");
	return 0;
}

#ifdef __APPLE__
static void print_name(const char *s)
{
	for (; *s; s++)
		putchar(*s == '\t' || *s == '\n' ? '?' : *s);	/* (either would end the field or the line) */
	putchar('\t');
}

static void print_mount(const struct statfs *m)
{
	printf("%x:%x\t", (unsigned)m->f_fsid.val[0], (unsigned)m->f_fsid.val[1]);
	print_name(m->f_mntfromname);
	print_name(m->f_mntonname);
	print_name(m->f_fstypename);
	printf("%s\t%u\n", m->f_flags & MNT_RDONLY ? "ro" : "rw", (unsigned)m->f_owner);
}

static int print_mounts(void)
{
	struct statfs *m;
	int i, n = getmntinfo(&m, MNT_NOWAIT);

	for (i = 0; i < n; i++)
		print_mount(&m[i]);
	return n > 0 ? 0 : 2;
}

#ifdef LINUXFS_PROBE_TEST_STAT
/* tests: a filesystem that denies this user, or never answers */
static int test_stat(const char *path, struct stat *st)
{
	const char *how = getenv("PROBE_TEST_STAT");

	if (how && strcmp(how, "hang") == 0)
		for (;;)
			pause();
	(void)path;
	(void)st;
	errno = EACCES;
	return -1;
}
#define stat(p, s) test_stat(p, s)
#endif

/* The mount PATH is the root of, into *OUT: 1; 0 when it is none's; -1 when the filesystem does not say. No name is compared: a directory
 * whose parent is on another device is a mount's root, and its st_dev is that mount's ID (f_fsid.val[0]) in the table. The table's own name for it
 * may be out of date (a folder above it was renamed), or another mount's by now. */
static int mount_of(const char *path, struct statfs *out)
{
	char up[MAXPATHLEN + 4];
	struct stat st, above;
	struct statfs *m;
	int i, n;

	if (stat(path, &st) != 0)
		return errno == ENOENT || errno == ENOTDIR ? 0 : -1;
	if (!S_ISDIR(st.st_mode))
		return 0;
	if ((size_t)snprintf(up, sizeof up, "%s/..", path) >= sizeof up || stat(up, &above) != 0)
		return -1;
	if (above.st_dev == st.st_dev && above.st_ino != st.st_ino)	/* (/ is its own parent) */
		return 0;
	n = getmntinfo(&m, MNT_NOWAIT);
	for (i = n - 1; i >= 0; i--)
		if ((dev_t)m[i].f_fsid.val[0] == st.st_dev) {
			*out = m[i];
			return 1;
		}
	return n > 0 ? 0 : -1;
}

/* What --mount-at answers, its exit status too. A dead macFUSE mount can hang whoever asks it anything, so a child asks and has SECONDS; it is
 * killed, and not waited for, since it may not die (so it holds none of our output open). When it cannot say, *OUT is the topmost mount the
 * table has PATH itself, byte for byte, as the name of, if any. */
enum { AT_ROOT = 0, AT_NONE = 1, AT_ERROR = 2, AT_SILENT = 3, AT_UNSURE = 4 };
static int ask(const char *path, int seconds, struct statfs *out)
{
	struct { int found; struct statfs m; } a;
	struct statfs *m;
	struct pollfd p;
	size_t got = 0;
	int fds[2], i, n, named = 0;
	pid_t pid;

	memset(out, 0, sizeof *out);
	if (pipe(fds) != 0 || (pid = fork()) < 0) {
		fprintf(stderr, "linuxfs-probe: %s\n", strerror(errno));
		return AT_ERROR;
	}
	if (pid == 0) {
		int null = open("/dev/null", O_RDWR);

		for (i = 0; i < 3; i++)
			if (null < 0 || dup2(null, i) < 0)
				close(i);
		memset(&a, 0, sizeof a);
		a.found = mount_of(path, &a.m);
		_exit(write(fds[1], &a, sizeof a) == (ssize_t)sizeof a ? 0 : 1);
	}
	close(fds[1]);
	p.fd = fds[0];
	p.events = POLLIN;
	while (got < sizeof a && poll(&p, 1, seconds * 1000) > 0) {
		ssize_t r = read(fds[0], (char *)&a + got, sizeof a - got);

		if (r <= 0)
			break;
		got += r;
	}
	close(fds[0]);
	kill(pid, SIGKILL);
	if (got == sizeof a && a.found >= 0) {
		*out = a.m;
		return a.found ? AT_ROOT : AT_NONE;
	}
	if ((n = getmntinfo(&m, MNT_NOWAIT)) <= 0)
		return AT_ERROR;
	for (i = 0; i < n; i++)
		if (strcmp(m[i].f_mntonname, path) == 0) {
			*out = m[i];
			named++;
		}
	if (got != sizeof a)
		return AT_SILENT;
	return named == 0 ? AT_NONE : named == 1 ? AT_ROOT : AT_UNSURE;	/* (denied) */
}

static int mount_at(const char *path, int seconds)
{
	struct statfs m;
	int r = ask(path, seconds, &m);

	if (m.f_mntonname[0])
		print_mount(&m);
	return r;
}

/* platform: MEASURED on 10.9 -- the kernel unmounts by ID (sysctl vfs.generic.ctlbyfsid) for root alone: a user has EPERM, for his own mount too.
 *   unmount(2) takes any path that leads to the mount's root, where umount(8) and diskutil want the table's name for it. */
static int unmount_id(const char *id, const char *path, int flags)
{
	struct statfs m;
	char is[32];

	if (ask(path, 10, &m) != AT_ROOT)
		m.f_mntonname[0] = '\0';
	snprintf(is, sizeof is, "%x:%x", (unsigned)m.f_fsid.val[0], (unsigned)m.f_fsid.val[1]);
	if (!m.f_mntonname[0] || strcmp(is, id) != 0) {
		fprintf(stderr, "linuxfs-probe: %s is not where %s is mounted\n", path, id);
		return 1;
	}
	if (unmount(path, flags) != 0) {
		fprintf(stderr, "linuxfs-probe: %s: %s\n", path, strerror(errno));
		return 1;
	}
	return 0;
}
#endif

int main(int argc, char **argv)
{
	char lab[512], uuid[40], line[700];
	const char *type, *path;
	int fd, err, want_uuid = argc == 3 && strcmp(argv[1], "--uuid") == 0;

	if (argc == 2 && strcmp(argv[1], "--groups") == 0)
		return print_groups();
#ifdef __APPLE__
	if (argc == 2 && strcmp(argv[1], "--mounts") == 0)
		return print_mounts();
	if ((argc == 3 || argc == 4) && strcmp(argv[1], "--mount-at") == 0) {
		int seconds = argc == 4 ? atoi(argv[3]) : 2;

		if (seconds < 1 || seconds > 60) {
			fprintf(stderr, "linuxfs-probe: --mount-at: 1 to 60 seconds\n");
			return 2;
		}
		return mount_at(argv[2], seconds);
	}
	if ((argc == 4 || (argc == 5 && strcmp(argv[4], "force") == 0)) && strcmp(argv[1], "--unmount") == 0)
		return unmount_id(argv[2], argv[3], argc == 5 ? MNT_FORCE : 0);
	if (argc == 2 && strcmp(argv[1], "--mount-at") == 0)
		goto usage;
#endif
	if (argc >= 5 && strcmp(argv[1], "--access") == 0) {
		static const char *const names[] = { "rw", "ro", "refuse" };
		struct fsprefs p;
		const char *why;
		int i, ro = 0, login = 0;
		enum fsaccess a;

		/* the words name every preference that is on (the CLI resolved each, defaults included), so none is assumed */
		memset(&p, 0, sizeof p);
		for (i = 5; i < argc; i++) {
			if (strcmp(argv[i], "ro") == 0)
				ro = 1;
			else if (strcmp(argv[i], "readonly") == 0)
				p.readonly = 1;
			else if (strcmp(argv[i], "apfs-write") == 0)
				p.apfs_write = 1;
			else if (strcmp(argv[i], "before-login") == 0)
				login = 1;
			else
				goto usage;
		}
		a = fsrules_access(argv[2], fsrules_probe_flags(argv[3], argv[4]), ro, login, &p, &why);
		printf("%s%s%s\n", names[a], *why ? " " : "", why);
		return 0;
	}
	if (argc != 2 && !want_uuid) {
usage:
		fprintf(stderr, "usage: linuxfs-probe PATH\n       linuxfs-probe --uuid PATH\n"
			"       linuxfs-probe --access TYPE FUSION FLAGS [ro] [readonly] [apfs-write] [before-login]\n"
			"       linuxfs-probe --groups\n       linuxfs-probe --mounts\n       linuxfs-probe --mount-at PATH [SECONDS]\n"
			"       linuxfs-probe --unmount ID PATH [force]\n");
		return 2;
	}
	path = argv[argc - 1];
	fd = open(path, O_RDONLY);
	if (fd < 0) {
		fprintf(stderr, "linuxfs-probe: %s: %s\n", path, strerror(errno));
		return 2;
	}
	type = linuxfs_probe_fd(fd, lab, sizeof(lab), &err);
	close(fd);
	if (err) {
		fprintf(stderr, "linuxfs-probe: %s: %s\n", path, strerror(err));
		return 2;
	}
	if (want_uuid) {
		if (!type || linuxfs_probe_uuid(uuid, sizeof(uuid)) != 0)
			return 1;
		printf("%s\n", uuid);
		return 0;
	}
	if (!type) {
		printf("unknown\n");
		return 1;
	}
	if (linuxfs_probe_line(line, sizeof line, type, lab) != 0)
		return 2;
	printf("%s\n", line);
	return 0;
}
#endif
