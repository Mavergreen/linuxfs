/* All descriptors, paths and media observations are synthetic. */
#include "media-darwin.h"

#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>

#ifndef O_EXLOCK
#define O_EXLOCK 0x40000000
#endif

struct media_node;
static int extent(int, const char *, struct media_node *);
static enum media_overlap slice_layout(int, const char *, const struct media_node *);
static enum media_overlap mount_overlap(int, const char *, int);
static int usable_gpt_slice(struct media_node);
static int fake_open(const char *, int, ...);
static int fake_close(int);
static int fake_lstat(const char *, struct stat *);
static int fake_fstat(int, struct stat *);
static int fake_ftruncate(int, off_t);

#define open fake_open
#define close fake_close
#define lstat fake_lstat
#define fstat fake_fstat
#define ftruncate fake_ftruncate
#include "admission.h"

enum fault {
	NONE, READ_FAILED, UNRESOLVED, NOT_LEAF, NO_SCHEME,
	LOCK_FAILED, HELD_UNKNOWN, ID, SCHEME, WHOLE, LEAF, DEVICE, BACKING, OFFSET, LENGTH,
	LAYOUT_UNKNOWN, SIBLING, MOUNTS_UNKNOWN, MOUNTED, BAD_GPT, FINAL_UNKNOWN, FINAL_SIBLING,
	LAST_EXTENT_FAILED, REPLACED_AFTER_PROBE,
	SPECIAL_FILE, FILE_CHANGED, STAT_FAILED, TRUNCATE_FAILED
};
enum { READER = 10, WRITER, FILE_FD };
static const char raw[] = "/dev/rdisk999999s1", block[] = "/dev/disk999999s1";
static enum fault fault;
static int live, opens, observations, layouts, mounted_checks, gpt_checks, stats, truncations;
static const char *target;

static void setup(const char *path, enum fault inject)
{
	assert(!live);
	target = path;
	fault = inject;
	opens = observations = layouts = mounted_checks = gpt_checks = stats = truncations = 0;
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
	assert(opens == 2 && observations == 1);
	assert((flags & O_ACCMODE) == O_RDWR);
	assert((flags & O_EXLOCK) && (flags & O_NONBLOCK) && (flags & O_CLOEXEC));
	if (fault == LOCK_FAILED) { errno = EWOULDBLOCK; return -1; }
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
	*n = (struct media_node){ { 1, 4096, 8192 }, 2, 3, 4, 5, 1 };
	if (fault == REPLACED_AFTER_PROBE) n->id++;
	switch (++observations) {
	case 1:
		assert(fd == READER);
		if (fault == NOT_LEAF) n->leaf = 0;
		if (fault == NO_SCHEME) n->scheme = 0;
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

static enum media_overlap slice_layout(int fd, const char *path, const struct media_node *n)
{
	assert(fd == WRITER && live == fd && !strcmp(path, target) && n && n->id);
	assert(observations == 2 && layouts == gpt_checks);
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
	assert(fd == WRITER && live == fd && !strcmp(path, target) && !journal);
	assert(layouts == 1 && !mounted_checks);
	mounted_checks++;
	if (fault == MOUNTS_UNKNOWN) return MEDIA_UNKNOWN;
	return fault == MOUNTED ? MEDIA_OVERLAP : MEDIA_DISJOINT;
}

static int usable_gpt_slice(struct media_node n)
{
	assert(live == WRITER && mounted_checks == 1 && !gpt_checks && n.id);
	gpt_checks++;
	return fault != BAD_GPT;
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

int main(void)
{
	int i, fd;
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
		assert(opens == (i <= NO_SCHEME ? 1 : 2));
		if (i == LOCK_FAILED) assert(errno == EWOULDBLOCK);
		if (i == BAD_GPT) assert(errno == ERANGE);
		if (i == REPLACED_AFTER_PROBE) assert(observations == 3);
	}
	for (i = 0; i < 3; i++) {
		setup(raw, NONE);
		assert(media_darwin_formatter_file(raw, invalid[i], 0) == -1 && !opens);
	}
	setup(block, NONE);
	fd = media_darwin_formatter_file(block, O_RDWR, 0);
	assert(fd == WRITER && live == fd && observations == 3 && layouts == 2);
	close(fd);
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
	puts("formatter lock, identity, layout, mount, GPT and file fault tests passed");
	return 0;
}
