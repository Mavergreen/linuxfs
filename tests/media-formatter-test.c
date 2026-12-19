/* All descriptors, paths and media observations are synthetic. */
#include "media-darwin.h"

#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

#ifndef O_EXLOCK
#define O_EXLOCK 0x40000000
#endif

struct media_node;
static int extent(int, const char *, struct media_node *);
static int read_physical_block(int, const char *, uint32_t, uint32_t *, int);
static enum media_overlap root_overlap(struct media_node, const char *);
static enum media_overlap slice_layout(int, const char *, const struct media_node *);
static enum media_overlap mount_overlap(int, const char *, int);
static int usable_gpt_slice(struct media_node);
static int formatter_wipe(int, const char *);
static int fake_open(const char *, int, ...);
static int fake_close(int);
static int fake_lstat(const char *, struct stat *);
static int fake_fstat(int, struct stat *);
static int fake_ftruncate(int, off_t);
static int fake_nanosleep(const struct timespec *, struct timespec *);
static FILE *fake_stderr;

#define open fake_open
#define close fake_close
#define lstat fake_lstat
#define fstat fake_fstat
#define ftruncate fake_ftruncate
#define nanosleep fake_nanosleep
#ifdef stderr
#undef stderr
#endif
#define stderr fake_stderr
#include "admission.h"

enum fault {
	NONE, READ_FAILED, UNRESOLVED, ROOT_SLICE, ROOT_UNKNOWN,
	NOT_LEAF_WHOLE, NOT_LEAF_OTHER, BAD_SECTOR, MOUNTED_BEFORE_LOCK,
	LOCK_FAILED_PERM, LOCK_FAILED_RETRY_EXHAUSTED,
	HELD_UNKNOWN, ID, SCHEME, WHOLE, LEAF, DEVICE, BACKING, OFFSET, LENGTH,
	ROOT_AFTER_LOCK, LAYOUT_UNKNOWN, SIBLING, MOUNTS_UNKNOWN, MOUNTED,
	BAD_GPT, FINAL_UNKNOWN, FINAL_SIBLING,
	LAST_EXTENT_FAILED, REPLACED_AFTER_PROBE,
	SPECIAL_FILE, FILE_CHANGED, STAT_FAILED, TRUNCATE_FAILED
};
enum { READER = 10, WRITER, FILE_FD };
static const char raw[] = "/dev/rdisk999999s1", block[] = "/dev/disk999999s1";
static enum fault fault;
static int live, opens, observations, root_checks, layouts, mounted_checks, gpt_checks, stats, truncations, sleeps;
static int retry_eagain, non_gpt, partitionless, wipes, wipe_fails;
static const char *target;

static void reset_stderr(void)
{
	if (fake_stderr) fclose(fake_stderr);
	fake_stderr = tmpfile();
	assert(fake_stderr);
}

static void read_stderr(char *buf, size_t n)
{
	size_t got;
	assert(fflush(fake_stderr) == 0);
	rewind(fake_stderr);
	got = fread(buf, 1, n - 1, fake_stderr);
	buf[got] = '\0';
}

static void setup(const char *path, enum fault inject)
{
	assert(!live);
	target = path;
	fault = inject;
	opens = observations = root_checks = layouts = mounted_checks = gpt_checks = stats = truncations = sleeps = 0;
	retry_eagain = 0;
	non_gpt = 0;
	partitionless = 0;
	reset_stderr();
}

static int fake_nanosleep(const struct timespec *req, struct timespec *rem)
{
	(void)rem;
	assert(req && req->tv_sec == 0 && req->tv_nsec == 100000000L);
	sleeps++;
	return 0;
}

static int fake_open(const char *path, int flags, ...)
{
	assert(!live && !strcmp(path, target));
	assert((flags & O_NOFOLLOW) && !(flags & O_TRUNC));
	opens++;
	if (target != raw && target != block) {
		assert(flags & O_NONBLOCK);
		return live = FILE_FD;
	}
	if ((flags & O_ACCMODE) == O_RDONLY) {
		assert(opens == 1);
		if (fault == READ_FAILED) { errno = EACCES; return -1; }
		return live = READER;
	}
	assert(opens >= 2 && observations == 1);
	assert((flags & O_ACCMODE) == O_RDWR);
	assert((flags & O_EXLOCK) && (flags & O_NONBLOCK) && (flags & O_CLOEXEC));
	if (fault == LOCK_FAILED_PERM) { errno = EACCES; return -1; }
	if (fault == LOCK_FAILED_RETRY_EXHAUSTED) { errno = EAGAIN; return -1; }
	if (retry_eagain > 0) {
		retry_eagain--;
		errno = EAGAIN;
		return -1;
	}
	return live = WRITER;
}

static int fake_close(int fd)
{
	assert(live && fd == live);
	live = 0;
	return 0;
}

static int extent(int fd, const char *path, struct media_node *n)
{
	assert(fd == live && !strcmp(path, target));
	*n = (struct media_node){
		{ 1, partitionless ? 0 : 4096, 8192 },
		2, partitionless ? 0 : 3, 4, 5, 512, 1, !(non_gpt || partitionless), partitionless
	};
	if (fault == REPLACED_AFTER_PROBE) n->id++;
	switch (++observations) {
	case 1:
		assert(fd == READER);
		if (fault == NOT_LEAF_WHOLE) { n->leaf = 0; n->is_whole = 1; n->scheme = 0; n->is_gpt = 0; }
		if (fault == NOT_LEAF_OTHER) n->leaf = 0;
		if (fault == BAD_SECTOR) n->logical_block = 1536;
		return fault != UNRESOLVED;
	case 2:
		assert(fd == WRITER);
		switch (fault) {
		case ID: n->id++; break;
		case SCHEME: n->scheme++; break;
		case WHOLE: n->whole++; break;
		case LEAF: n->leaf = 0; break;
		case DEVICE: n->rdev++; break;
		case BACKING: n->extent.backing++; break;
		case OFFSET: n->extent.offset++; break;
		case LENGTH: n->extent.length++; break;
		default: break;
		}
		return fault != HELD_UNKNOWN;
	default:
		assert(fd == WRITER && layouts == 2 && observations == 3);
		return fault != LAST_EXTENT_FAILED;
	}
}

static int read_physical_block(int fd, const char *path, uint32_t logical,
    uint32_t *out, int emit_stderr)
{
	assert(fd == live && !strcmp(path, target) && emit_stderr);
	*out = logical;
	return 1;
}

static enum media_overlap root_overlap(struct media_node n, const char *path)
{
	assert(path && !strcmp(path, target) && n.id);
	root_checks++;
	if (fault == ROOT_SLICE) return MEDIA_OVERLAP;
	if (fault == ROOT_UNKNOWN) return MEDIA_UNKNOWN;
	if (fault == ROOT_AFTER_LOCK && root_checks == 2) return MEDIA_OVERLAP;
	return MEDIA_DISJOINT;
}

static enum media_overlap slice_layout(int fd, const char *path, const struct media_node *n)
{
	assert(fd == WRITER && live == fd && !strcmp(path, target) && n && n->id);
	assert(observations == 2 && gpt_checks == ((non_gpt || partitionless) ? 0 : layouts));
	if (++layouts == 1) {
		if (fault == LAYOUT_UNKNOWN) return MEDIA_UNKNOWN;
		if (fault == SIBLING) return MEDIA_OVERLAP;
	} else {
		if (fault == FINAL_UNKNOWN) return MEDIA_UNKNOWN;
		if (fault == FINAL_SIBLING) return MEDIA_OVERLAP;
	}
	return MEDIA_DISJOINT;
}

static enum media_overlap mount_overlap(int fd, const char *path, int journal)
{
	assert(fd == live && !strcmp(path, target) && !journal);
	mounted_checks++;
	if (mounted_checks == 1) {
		assert(fd == READER && !layouts);
		return fault == MOUNTED_BEFORE_LOCK ? MEDIA_OVERLAP : MEDIA_DISJOINT;
	}
	assert(fd == WRITER && layouts == 1);
	if (fault == MOUNTS_UNKNOWN) return MEDIA_UNKNOWN;
	return fault == MOUNTED ? MEDIA_OVERLAP : MEDIA_DISJOINT;
}

static int usable_gpt_slice(struct media_node n)
{
	assert(live == WRITER && mounted_checks == 2 && !gpt_checks && n.id && n.is_gpt);
	gpt_checks++;
	return fault != BAD_GPT;
}

static int formatter_wipe(int fd, const char *path)
{
	assert(fd == WRITER && live == fd && !strcmp(path, target));
	assert(observations == 3 && layouts == 2);
	wipes++;
	return wipe_fails ? -1 : 0;
}

static int fake_lstat(const char *path, struct stat *st)
{
	assert(!strcmp(path, target) && !opens);
	st->st_mode = fault == SPECIAL_FILE ? S_IFCHR : S_IFREG;
	return 0;
}

static int fake_fstat(int fd, struct stat *st)
{
	assert(live == FILE_FD && fd == live && !truncations);
	stats++;
	if (fault == STAT_FAILED) { errno = EIO; return -1; }
	st->st_mode = fault == FILE_CHANGED ? S_IFBLK : S_IFREG;
	return 0;
}

static int fake_ftruncate(int fd, off_t size)
{
	assert(live == FILE_FD && fd == live && size == 0 && stats == 1);
	assert(fault == NONE || fault == TRUNCATE_FAILED);
	truncations++;
	if (fault == TRUNCATE_FAILED) { errno = ENOSPC; return -1; }
	return 0;
}

static void test_exlock_transient_retry(void)
{
	char err[512];
	int fd;

	setup(block, NONE);
	retry_eagain = 2;
	fd = media_darwin_open_formatter(block);
	assert(fd == WRITER && live == fd && opens == 4 && sleeps == 2);
	close(fd);

	setup(block, LOCK_FAILED_RETRY_EXHAUSTED);
	errno = 0;
	assert(media_darwin_open_formatter(block) == -1);
	assert(errno == EBUSY && !live && opens == 17 && sleeps == 15);
	read_stderr(err, sizeof(err));
	assert(strstr(err, "busy") != NULL);

	setup(block, ROOT_SLICE);
	assert(media_darwin_open_formatter(block) == -1);
	assert(!live && opens == 1 && sleeps == 0);
	read_stderr(err, sizeof(err));
	assert(strstr(err, "startup volume") != NULL);

	setup(block, MOUNTED_BEFORE_LOCK);
	assert(media_darwin_open_formatter(block) == -1);
	assert(!live && opens == 1 && sleeps == 0);
	read_stderr(err, sizeof(err));
	assert(strstr(err, "mounted") != NULL);
}

int main(void)
{
	int i, fd;
	char err[512];
	const int invalid[] = { O_WRONLY, O_RDWR | O_TRUNC, O_RDWR | O_CREAT };
	setup(raw, NONE);
	fd = media_darwin_formatter_file(raw, O_RDONLY, 0);
	assert(fd == READER && observations == 1);
	close(fd);
	for (i = READ_FAILED; i <= REPLACED_AFTER_PROBE; i++) {
		setup(block, i);
		errno = 0;
		assert(media_darwin_formatter_file(block, O_RDWR, 0) == -1);
		assert(errno && !live && !truncations);
		if (i <= MOUNTED_BEFORE_LOCK) assert(opens == 1);
		else if (i == LOCK_FAILED_RETRY_EXHAUSTED) assert(opens == 17 && sleeps == 15 && errno == EBUSY);
		else assert(opens == 2 && sleeps == 0);
		if (i == LOCK_FAILED_PERM) assert(errno == EACCES);
		if (i == BAD_GPT) assert(errno == ERANGE);
		if (i == REPLACED_AFTER_PROBE) assert(observations == 3);
		if (i == NOT_LEAF_WHOLE) {
			read_stderr(err, sizeof(err));
			assert(strstr(err, "whole disk has partitions") != NULL);
		}
		if (i == ROOT_SLICE || i == ROOT_AFTER_LOCK) {
			read_stderr(err, sizeof(err));
			assert(strstr(err, "startup volume") != NULL);
		}
	}
	for (i = 0; i < 3; i++) {
		setup(raw, NONE);
		assert(media_darwin_formatter_file(raw, invalid[i], 0) == -1 && !opens);
	}
	assert(!wipes);
	setup(block, NONE);
	wipe_fails = 1;
	errno = 0;
	assert(media_darwin_formatter_file(block, O_RDWR, 0) == -1);
	assert(errno == EIO && !live && wipes == 1);
	read_stderr(err, sizeof(err));
	assert(strstr(err, "stale filesystem signatures") != NULL);
	wipe_fails = 0;
	setup(block, NONE);
	fd = media_darwin_formatter_file(block, O_RDWR, 0);
	assert(fd == WRITER && live == fd && observations == 3 && layouts == 2 && gpt_checks == 1);
	assert(wipes == 2);
	close(fd);
	/* only the first admitted writer of the process wipes */
	setup(block, NONE);
	fd = media_darwin_formatter_file(block, O_RDWR, 0);
	assert(fd == WRITER && live == fd && wipes == 2);
	close(fd);
	setup(raw, NONE);
	fd = media_darwin_formatter_file(raw, O_RDONLY, 0);
	assert(fd == READER && wipes == 2);
	close(fd);
	setup(block, NONE);
	non_gpt = 1;
	fd = media_darwin_open_formatter(block);
	assert(fd == WRITER && live == fd && gpt_checks == 0);
	close(fd);
	setup(block, NONE);
	partitionless = 1;
	fd = media_darwin_open_formatter(block);
	assert(fd == WRITER && live == fd && gpt_checks == 0);
	close(fd);
	test_exlock_transient_retry();
	for (i = SPECIAL_FILE; i <= TRUNCATE_FAILED; i++) {
		setup("image", i);
		assert(media_darwin_formatter_file(target, O_RDWR | O_TRUNC, 0) == -1);
		assert(!live && opens == (i != SPECIAL_FILE));
		assert(truncations == (i == TRUNCATE_FAILED));
	}
	setup("image", NONE);
	fd = media_darwin_formatter_file(target, O_RDWR | O_TRUNC, 0);
	assert(fd == FILE_FD && truncations == 1);
	close(fd);
	fclose(fake_stderr);
	puts("formatter lock, identity, layout, mount, root, retry, GPT, wipe and file fault tests passed");
	return 0;
}
