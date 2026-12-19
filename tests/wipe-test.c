#define _POSIX_C_SOURCE 200809L

#include <assert.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "wipe.h"

#define KIB (1024ULL)
#define MIB (1024ULL * 1024ULL)
#define GIB (1024ULL * 1024ULL * 1024ULL)

struct range {
	uint64_t start;
	uint64_t end;
};

struct mock_target {
	int fd;
	uint64_t length;
	uint32_t block_size;
	int check_limit; /* < 0 means unlimited */
	int check_calls;
	int write_calls;
	int flush_calls;
	int fail_write_after; /* < 0 means never */
	int fail_write_errno;
	int short_write_on; /* <= 0 means never */
	int eintr_on; /* <= 0 means never */
	int fail_flush;
	int enforce_alignment;
	uint64_t total_written;
	struct range ranges[16];
	size_t range_count;
};

static int open_temp_file(uint64_t size)
{
	const char *tmp = getenv("TMPDIR");
	char path[512];
	int fd, rc;

	if (!tmp || !tmp[0])
		tmp = "/tmp";
	snprintf(path, sizeof(path), "%s/wipe-test-img.XXXXXX", tmp);
	fd = mkstemp(path);
	assert(fd >= 0);
	rc = unlink(path);
	assert(rc == 0);
	rc = ftruncate(fd, (off_t)size);
	assert(rc == 0);
	(void)rc;
	return fd;
}

static void pwrite_all(int fd, const void *buf, size_t len, off_t off)
{
	const unsigned char *p = buf;
	size_t done = 0;

	while (done < len) {
		ssize_t w = pwrite(fd, p + done, len - done, off + (off_t)done);
		assert(w > 0);
		done += (size_t)w;
	}
}

static void pread_all(int fd, void *buf, size_t len, off_t off)
{
	unsigned char *p = buf;
	size_t done = 0;

	while (done < len) {
		ssize_t r = pread(fd, p + done, len - done, off + (off_t)done);
		assert(r > 0);
		done += (size_t)r;
	}
}

static void assert_all_zero(int fd, uint64_t start, uint64_t end)
{
	unsigned char buf[65536];
	uint64_t pos = start;

	while (pos < end) {
		size_t n = sizeof(buf);
		size_t i;

		if (end - pos < n)
			n = (size_t)(end - pos);
		pread_all(fd, buf, n, (off_t)pos);
		for (i = 0; i < n; i++)
			assert(buf[i] == 0);
		pos += n;
	}
}

static void assert_bytes_at(int fd, off_t off, const void *expected, size_t len)
{
	unsigned char buf[64];

	assert(len <= sizeof(buf));
	pread_all(fd, buf, len, off);
	assert(memcmp(buf, expected, len) == 0);
}

static int mock_check(void *ctx)
{
	struct mock_target *m = ctx;

	m->check_calls++;
	if (m->check_limit >= 0 && m->check_calls > m->check_limit)
		return 0;
	return 1;
}

static ssize_t mock_write(void *ctx, const void *buf, size_t len, off_t off)
{
	struct mock_target *m = ctx;
	const unsigned char *bytes = buf;
	size_t i;

	assert(buf != NULL);
	assert(off >= 0);
	assert((uint64_t)off <= m->length);
	assert(len <= m->length - (uint64_t)off);
	assert(len > 0);

	if (m->enforce_alignment) {
		assert(((uintptr_t)buf % 4096) == 0);
		assert(((uint64_t)off % m->block_size) == 0);
		assert((len % m->block_size) == 0);
		assert(len <= 131072);
	}

	for (i = 0; i < len; i++)
		assert(bytes[i] == 0);

	m->write_calls++;
	if (m->eintr_on > 0 && m->write_calls == m->eintr_on) {
		errno = EINTR;
		return -1;
	}
	if (m->fail_write_after >= 0 && m->write_calls > m->fail_write_after) {
		errno = m->fail_write_errno ? m->fail_write_errno : EIO;
		return -1;
	}
	if (m->short_write_on > 0 && m->write_calls == m->short_write_on) {
		assert(len >= 2);
		return (ssize_t)(len / 2);
	}

	if (m->fd >= 0)
		pwrite_all(m->fd, buf, len, off);

	m->total_written += len;
	if (m->range_count > 0 &&
	    m->ranges[m->range_count - 1].end == (uint64_t)off) {
		m->ranges[m->range_count - 1].end = (uint64_t)off + len;
	} else {
		assert(m->range_count < sizeof(m->ranges) / sizeof(m->ranges[0]));
		m->ranges[m->range_count].start = (uint64_t)off;
		m->ranges[m->range_count].end = (uint64_t)off + len;
		m->range_count++;
	}

	return (ssize_t)len;
}

static int mock_flush(void *ctx)
{
	struct mock_target *m = ctx;

	m->flush_calls++;
	if (m->fail_flush) {
		errno = EIO;
		return -1;
	}
	if (m->fd >= 0)
		return fsync(m->fd);
	return 0;
}

static struct wipe_io make_io(struct mock_target *m)
{
	struct wipe_io io;

	io.context = m;
	io.length = m->length;
	io.block_size = m->block_size;
	io.check = mock_check;
	io.write = mock_write;
	io.flush = mock_flush;
	return io;
}

static void init_mock(struct mock_target *m, int fd, uint64_t length, uint32_t block_size)
{
	memset(m, 0, sizeof(*m));
	m->fd = fd;
	m->length = length;
	m->block_size = block_size;
	m->check_limit = -1;
	m->fail_write_after = -1;
	m->enforce_alignment = 1;
}

static void test_wipes_leading_trailing_and_btrfs_backups(void)
{
	const uint64_t length = 70 * MIB;
	int fd = open_temp_file(length);
	struct mock_target m;
	struct wipe_io io;

	/* Plant stale filesystem signatures. */
	pwrite_all(fd, "NXSB\x00\x00\x10\x00", 8, 0);
	pwrite_all(fd, "H+\x00\x04", 4, 1024);
	pwrite_all(fd, "\x53\xef", 2, 1080);
	pwrite_all(fd, "_BHRfS_M", 8, 65536);
	pwrite_all(fd, "_BHRfS_M", 8, 65536 + 64);
	pwrite_all(fd, "_BHRfS_M", 8, (off_t)(64 * MIB));
	pwrite_all(fd, "_BHRfS_M", 8, (off_t)(64 * MIB + 64));
	pwrite_all(fd, "_BHRfS_M", 8, (off_t)(64 * MIB + 64 * KIB - 8));
	pwrite_all(fd, "H+ALT__NTFSBAK", 14, (off_t)(length - 1024));
	pwrite_all(fd, "TAILEND", 7, (off_t)(length - 512));

	/* Plant middle payload bytes that must remain untouched. */
	pwrite_all(fd, "AFTER_HEAD", 10, (off_t)(2 * MIB));
	pwrite_all(fd, "MIDDLE_PAYLOAD", 14, (off_t)(10 * MIB));
	pwrite_all(fd, "BEFORE_BTRFS1", 13, (off_t)(64 * MIB - 4096));
	pwrite_all(fd, "AFTER_BTRFS1", 12, (off_t)(64 * MIB + 64 * KIB));
	pwrite_all(fd, "BEFORE_TAIL", 11, (off_t)(length - 2 * MIB - 4096));

	init_mock(&m, fd, length, 512);
	io = make_io(&m);
	{
		int rc = media_wipe_signatures(&io);
		assert(rc == 0);
		(void)rc;
	}
	assert(m.flush_calls == 1);

	assert(m.range_count == 3);
	assert(m.ranges[0].start == 0 && m.ranges[0].end == 2 * MIB);
	assert(m.ranges[1].start == 64 * MIB && m.ranges[1].end == 64 * MIB + 64 * KIB);
	assert(m.ranges[2].start == length - 2 * MIB && m.ranges[2].end == length);

	assert_all_zero(fd, 0, 2 * MIB);
	assert_all_zero(fd, 64 * MIB, 64 * MIB + 64 * KIB);
	assert_all_zero(fd, length - 2 * MIB, length);

	assert_bytes_at(fd, (off_t)(2 * MIB), "AFTER_HEAD", 10);
	assert_bytes_at(fd, (off_t)(10 * MIB), "MIDDLE_PAYLOAD", 14);
	assert_bytes_at(fd, (off_t)(64 * MIB - 4096), "BEFORE_BTRFS1", 13);
	assert_bytes_at(fd, (off_t)(64 * MIB + 64 * KIB), "AFTER_BTRFS1", 12);
	assert_bytes_at(fd, (off_t)(length - 2 * MIB - 4096), "BEFORE_TAIL", 11);

	close(fd);
}

static void test_small_partition_no_overrun(void)
{
	const uint64_t length = 1 * MIB;
	unsigned char fill[65536];
	uint32_t blocks[2] = {512, 4096};
	size_t b;

	memset(fill, 0xA5, sizeof(fill));
	for (b = 0; b < 2; b++) {
		int fd = open_temp_file(length);
		struct mock_target m;
		struct wipe_io io;
		struct stat st;
		uint64_t pos;
		int rc;

		for (pos = 0; pos < length; pos += sizeof(fill))
			pwrite_all(fd, fill, sizeof(fill), (off_t)pos);

		init_mock(&m, fd, length, blocks[b]);
		io = make_io(&m);
		rc = media_wipe_signatures(&io);
		assert(rc == 0);
		assert(m.flush_calls == 1);
		assert(m.total_written == length);
		assert(m.range_count == 1);
		assert(m.ranges[0].start == 0 && m.ranges[0].end == length);

		rc = fstat(fd, &st);
		assert(rc == 0);
		(void)rc;
		assert((uint64_t)st.st_size == length);
		assert_all_zero(fd, 0, length);

		close(fd);
	}
}

static void test_4k_sector_alignment(void)
{
	const uint64_t lengths[] = {
		70 * MIB,
		70 * MIB + 512,
		3 * MIB,
		64 * MIB + 32 * KIB
	};
	size_t i;

	for (i = 0; i < sizeof(lengths) / sizeof(lengths[0]); i++) {
		struct mock_target m;
		struct wipe_io io;
		int rc;

		init_mock(&m, -1, lengths[i], 4096);
		io = make_io(&m);
		rc = media_wipe_signatures(&io);
		assert(rc == 0);
		(void)rc;
		assert(m.flush_calls == 1);
		assert(m.write_calls > 0);
	}
}

static void test_aborts_when_check_fails(void)
{
	struct mock_target m;
	struct wipe_io io;
	int rc;

	/* Fail mid-wipe after 3 chunks. */
	init_mock(&m, -1, 70 * MIB, 4096);
	m.check_limit = 3;
	io = make_io(&m);
	rc = media_wipe_signatures(&io);
	assert(rc == -1);
	assert(m.write_calls == 3);
	assert(m.check_calls == 4);
	assert(m.flush_calls == 0);

	/* Fail immediately on first check. */
	init_mock(&m, -1, 70 * MIB, 4096);
	m.check_limit = 0;
	io = make_io(&m);
	rc = media_wipe_signatures(&io);
	assert(rc == -1);
	(void)rc;
	assert(m.write_calls == 0);
	assert(m.check_calls == 1);
	assert(m.flush_calls == 0);
}

static void test_256gib_btrfs_backup_and_coalescing(void)
{
	struct mock_target m;
	struct wipe_io io;
	int rc;

	/* 260 GiB includes both Btrfs backup superblocks plus head and tail. */
	init_mock(&m, -1, 260 * GIB, 4096);
	io = make_io(&m);
	rc = media_wipe_signatures(&io);
	assert(rc == 0);
	assert(m.flush_calls == 1);
	assert(m.range_count == 4);
	assert(m.ranges[0].start == 0 && m.ranges[0].end == 2 * MIB);
	assert(m.ranges[1].start == 64 * MIB && m.ranges[1].end == 64 * MIB + 64 * KIB);
	assert(m.ranges[2].start == 256 * GIB && m.ranges[2].end == 256 * GIB + 64 * KIB);
	assert(m.ranges[3].start == 260 * GIB - 2 * MIB && m.ranges[3].end == 260 * GIB);

	/* Overlapping head + tail (3 MiB) coalesces into [0, 3 MiB). */
	init_mock(&m, -1, 3 * MIB, 512);
	io = make_io(&m);
	rc = media_wipe_signatures(&io);
	assert(rc == 0);
	assert(m.range_count == 1);
	assert(m.ranges[0].start == 0 && m.ranges[0].end == 3 * MIB);

	/* Adjacent head + tail (4 MiB) coalesces into [0, 4 MiB). */
	init_mock(&m, -1, 4 * MIB, 4096);
	io = make_io(&m);
	rc = media_wipe_signatures(&io);
	assert(rc == 0);
	assert(m.range_count == 1);
	assert(m.ranges[0].start == 0 && m.ranges[0].end == 4 * MIB);

	/* 65 MiB: tail [63 MiB, 65 MiB) subsumes Btrfs backup 1 [64 MiB, 64 MiB + 64 KiB). */
	init_mock(&m, -1, 65 * MIB, 4096);
	io = make_io(&m);
	rc = media_wipe_signatures(&io);
	assert(rc == 0);
	assert(m.range_count == 2);
	assert(m.ranges[0].start == 0 && m.ranges[0].end == 2 * MIB);
	assert(m.ranges[1].start == 63 * MIB && m.ranges[1].end == 65 * MIB);

	/* 256 GiB + 1 MiB: tail subsumes Btrfs backup 2. */
	init_mock(&m, -1, 256 * GIB + 1 * MIB, 4096);
	io = make_io(&m);
	rc = media_wipe_signatures(&io);
	assert(rc == 0);
	(void)rc;
	assert(m.range_count == 3);
	assert(m.ranges[0].start == 0 && m.ranges[0].end == 2 * MIB);
	assert(m.ranges[1].start == 64 * MIB && m.ranges[1].end == 64 * MIB + 64 * KIB);
	assert(m.ranges[2].start == 256 * GIB - 1 * MIB &&
	    m.ranges[2].end == 256 * GIB + 1 * MIB);
}

static void test_error_paths(void)
{
	struct mock_target m;
	struct wipe_io io;
	const uint32_t bad_blocks[] = {0, 256, 513, 1536, 8192};
	size_t i;
	int rc;

	rc = media_wipe_signatures(NULL);
	assert(rc == -1);

	init_mock(&m, -1, 4 * MIB, 512);
	io = make_io(&m);
	io.check = NULL;
	rc = media_wipe_signatures(&io);
	assert(rc == -1);

	io = make_io(&m);
	io.write = NULL;
	rc = media_wipe_signatures(&io);
	assert(rc == -1);

	io = make_io(&m);
	io.flush = NULL;
	rc = media_wipe_signatures(&io);
	assert(rc == -1);

	io = make_io(&m);
	io.length = 0;
	rc = media_wipe_signatures(&io);
	assert(rc == -1);

	for (i = 0; i < sizeof(bad_blocks) / sizeof(bad_blocks[0]); i++) {
		io = make_io(&m);
		io.block_size = bad_blocks[i];
		rc = media_wipe_signatures(&io);
		assert(rc == -1);
	}

	/* Write error aborts without flush. */
	init_mock(&m, -1, 4 * MIB, 4096);
	m.fail_write_after = 2;
	m.fail_write_errno = EIO;
	io = make_io(&m);
	rc = media_wipe_signatures(&io);
	assert(rc == -1);
	assert(m.flush_calls == 0);

	/* Short write aborts without flush. */
	init_mock(&m, -1, 4 * MIB, 4096);
	m.short_write_on = 2;
	io = make_io(&m);
	rc = media_wipe_signatures(&io);
	assert(rc == -1);
	assert(m.flush_calls == 0);

	/* EINTR retries cleanly and succeeds. */
	init_mock(&m, -1, 4 * MIB, 4096);
	m.eintr_on = 2;
	io = make_io(&m);
	rc = media_wipe_signatures(&io);
	assert(rc == 0);
	assert(m.flush_calls == 1);
	assert(m.total_written == 4 * MIB);

	/* Flush failure returns -1. */
	init_mock(&m, -1, 1 * MIB, 4096);
	m.fail_flush = 1;
	io = make_io(&m);
	rc = media_wipe_signatures(&io);
	assert(rc == -1);
	(void)rc;
	assert(m.flush_calls == 1);
}

int main(void)
{
	test_wipes_leading_trailing_and_btrfs_backups();
	test_small_partition_no_overrun();
	test_4k_sector_alignment();
	test_aborts_when_check_fails();
	test_256gib_btrfs_backup_and_coalescing();
	test_error_paths();
	puts("wipe signature cases passed");
	return 0;
}
