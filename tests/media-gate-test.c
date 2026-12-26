/* Full host-agnostic tests for tools/media-darwin.c against fake IOKit/POSIX. */
#include "media.h"
#include "media-gpt.h"
#include "media-darwin.h"
#include "wipe.h"

#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#ifndef O_EXLOCK
#define O_EXLOCK 0x40000000
#endif
#ifndef O_SHLOCK
#define O_SHLOCK 0x20000000
#endif
#ifndef O_CLOEXEC
#define O_CLOEXEC 0x01000000
#endif
#ifndef O_NOFOLLOW
#define O_NOFOLLOW 0x00000100
#endif

/* Minimal CoreFoundation / IOKit shims. */
typedef const void *CFTypeRef;
typedef const char *CFStringRef;
typedef const void *CFBooleanRef;
typedef void *CFMutableDictionaryRef;
typedef unsigned int io_registry_entry_t;
typedef unsigned int io_service_t;
typedef unsigned int io_iterator_t;
typedef char io_name_t[128];
typedef int kern_return_t;

enum {
	IO_OBJECT_NULL = 0,
	KERN_SUCCESS = 0,
	kIOMasterPortDefault = 0,
	kIOServicePlane = 0,
	kCFNumberSInt64Type = 4,
	kCFStringEncodingASCII = 0x0600,
	FAKE_TYPE_NUM = 1,
	FAKE_TYPE_STR = 2,
	FAKE_TYPE_BOOL = 3
};

static const int fake_true_tok = 1, fake_false_tok = 0;
#define kCFBooleanTrue ((CFBooleanRef)&fake_true_tok)
#define kCFBooleanFalse ((CFBooleanRef)&fake_false_tok)
#define CFSTR(s) ((CFStringRef)(s))

enum {
	FAKE_MNT_LOCAL = 0x1000,
	FAKE_MNT_JOURNALED = 0x800000,
	FAKE_MNT_NOWAIT = 2
};
#define MNT_LOCAL FAKE_MNT_LOCAL
#define MNT_JOURNALED FAKE_MNT_JOURNALED
#define MNT_NOWAIT FAKE_MNT_NOWAIT

#define FAKE_DKIOCGETBLOCKSIZE _IOR('d', 24, uint32_t)
#define FAKE_DKIOCGETBLOCKCOUNT _IOR('d', 25, uint64_t)
#define FAKE_DKIOCGETPHYSICALBLOCKSIZE _IOR('d', 77, uint32_t)
#define FAKE_DKIOCSYNCHRONIZECACHE _IO('d', 22)
#undef DKIOCSYNCHRONIZECACHE
#define DKIOCSYNCHRONIZECACHE FAKE_DKIOCSYNCHRONIZECACHE
#define DKIOCGETBLOCKSIZE FAKE_DKIOCGETBLOCKSIZE
#define DKIOCGETBLOCKCOUNT FAKE_DKIOCGETBLOCKCOUNT
#define DKIOCGETPHYSICALBLOCKSIZE FAKE_DKIOCGETPHYSICALBLOCKSIZE

struct fake_fsid {
	int32_t val[2];
};

struct fake_statfs {
	uint32_t f_flags;
	struct fake_fsid f_fsid;
	char f_fstypename[16];
	char f_mntonname[1024];
	char f_mntfromname[1024];
};

struct fake_cfval {
	int type;
	int64_t num;
	const char *str;
};

struct fake_node {
	uint64_t id;
	const char *cls;
	const char *conforms; /* comma-separated or single extra class name */
	const char *bsd;
	int maj, min;
	int64_t size;
	int has_whole, whole;
	int has_leaf, leaf;
	uint64_t base;
	uint32_t logical_block, physical_block;
	int no_phys_ioctl;
	int phys_ioctl_errno;
	unsigned int parents[8];
	int nparents;
	unsigned int children[8];
	int nchildren;
};

struct fake_iter {
	int used;
	unsigned int items[16];
	int count;
	int pos;
};

struct fake_fd {
	int used;
	int flags;
	unsigned int node;
	int is_raw;
};

enum { MAX_NODES = 64, MAX_ITERS = 64, MAX_FDS = 32, MAX_MOUNTS = 32 };
static struct fake_node nodes[MAX_NODES];
static int nnodes = 1; /* index 0 reserved as IO_OBJECT_NULL */
static struct fake_iter iters[MAX_ITERS];
static struct fake_fd fds[MAX_FDS];
static struct fake_statfs mounts[MAX_MOUNTS];
static int nmounts;
static struct fake_statfs root_mount;
static struct fake_cfval cf_pool[16];
static int cf_idx;
static int fail_exlock_count;
static int fail_exlock_errno = EAGAIN;
static int fd_is_file, fsync_errno, cache_errno, cache_calls;
static int sleep_calls;
static FILE *fake_stderr;
static unsigned int match_id;
static int match_by_bsd;
static char match_bsd[64];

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

static void assert_no_iter_leaks(void)
{
	int i;
	for (i = 0; i < MAX_ITERS; i++)
		assert(!iters[i].used);
}

static void reset_world(void)
{
	assert_no_iter_leaks();
	memset(nodes, 0, sizeof(nodes));
	memset(iters, 0, sizeof(iters));
	memset(fds, 0, sizeof(fds));
	memset(mounts, 0, sizeof(mounts));
	memset(&root_mount, 0, sizeof(root_mount));
	nnodes = 1;
	nmounts = 0;
	fail_exlock_count = 0;
	fail_exlock_errno = EAGAIN;
	sleep_calls = 0;
	reset_stderr();
}

static unsigned int add_node(const char *cls, const char *conforms, const char *bsd,
    int maj, int min, int64_t size, int whole, int leaf, uint64_t base,
    uint32_t lblock, uint32_t pblock)
{
	unsigned int idx = (unsigned int)nnodes++;
	assert(nnodes <= MAX_NODES);
	nodes[idx].id = 1000 + idx;
	nodes[idx].cls = cls;
	nodes[idx].conforms = conforms;
	nodes[idx].bsd = bsd;
	nodes[idx].maj = maj;
	nodes[idx].min = min;
	nodes[idx].size = size;
	nodes[idx].has_whole = (whole >= 0);
	nodes[idx].whole = whole;
	nodes[idx].has_leaf = (leaf >= 0);
	nodes[idx].leaf = leaf;
	nodes[idx].base = base;
	nodes[idx].logical_block = lblock;
	nodes[idx].physical_block = pblock;
	return idx;
}

static void link_parent(unsigned int child, unsigned int parent)
{
	assert(nodes[child].nparents < 8);
	nodes[child].parents[nodes[child].nparents++] = parent;
	assert(nodes[parent].nchildren < 8);
	nodes[parent].children[nodes[parent].nchildren++] = child;
}

static void add_mount(const char *type, const char *from, const char *on, uint32_t flags, int32_t fsid0)
{
	struct fake_statfs *m = &mounts[nmounts++];
	assert(nmounts <= MAX_MOUNTS);
	m->f_flags = flags;
	m->f_fsid.val[0] = fsid0;
	strncpy(m->f_fstypename, type, sizeof(m->f_fstypename) - 1);
	strncpy(m->f_mntfromname, from, sizeof(m->f_mntfromname) - 1);
	strncpy(m->f_mntonname, on, sizeof(m->f_mntonname) - 1);
}

static void set_root(const char *type, const char *from, uint32_t flags, int32_t fsid0)
{
	memset(&root_mount, 0, sizeof(root_mount));
	root_mount.f_flags = flags;
	root_mount.f_fsid.val[0] = fsid0;
	strncpy(root_mount.f_fstypename, type, sizeof(root_mount.f_fstypename) - 1);
	strncpy(root_mount.f_mntfromname, from, sizeof(root_mount.f_mntfromname) - 1);
	strcpy(root_mount.f_mntonname, "/");
}

static dev_t fake_makedev(int maj, int min)
{
	return (dev_t)((maj << 24) | (min & 0xffffff));
}
static int fake_major(dev_t d) { return (int)((d >> 24) & 0xff); }
static int fake_minor(dev_t d) { return (int)(d & 0xffffff); }
#ifdef major
#undef major
#endif
#ifdef minor
#undef minor
#endif
#define major fake_major
#define minor fake_minor

static int CFGetTypeID(CFTypeRef v)
{
	const struct fake_cfval *c = v;
	return c->type;
}
static int CFNumberGetTypeID(void) { return FAKE_TYPE_NUM; }
static int CFStringGetTypeID(void) { return FAKE_TYPE_STR; }
static int CFNumberGetValue(CFTypeRef v, int type, int64_t *out)
{
	const struct fake_cfval *c = v;
	assert(type == kCFNumberSInt64Type);
	if (c->type != FAKE_TYPE_NUM) return 0;
	*out = c->num;
	return 1;
}
static int CFStringGetCString(CFTypeRef v, char *buf, size_t len, int enc)
{
	const struct fake_cfval *c = v;
	(void)enc;
	if (c->type != FAKE_TYPE_STR || strlen(c->str) + 1 > len) return 0;
	strcpy(buf, c->str);
	return 1;
}
static void CFRelease(CFTypeRef v) { (void)v; }

static CFTypeRef alloc_num(int64_t n)
{
	struct fake_cfval *c = &cf_pool[cf_idx++ % 16];
	c->type = FAKE_TYPE_NUM;
	c->num = n;
	return c;
}
static CFTypeRef alloc_str(const char *s)
{
	struct fake_cfval *c = &cf_pool[cf_idx++ % 16];
	c->type = FAKE_TYPE_STR;
	c->str = s;
	return c;
}

static CFTypeRef IORegistryEntryCreateCFProperty(io_registry_entry_t e, CFStringRef key, void *a, unsigned int o)
{
	const struct fake_node *n;
	(void)a; (void)o;
	if (!e || e >= (unsigned int)nnodes) return NULL;
	n = &nodes[e];
	if (!strcmp(key, "BSD Major")) return n->bsd ? alloc_num(n->maj) : NULL;
	if (!strcmp(key, "BSD Minor")) return n->bsd ? alloc_num(n->min) : NULL;
	if (!strcmp(key, "Size")) return n->size > 0 ? alloc_num(n->size) : NULL;
	if (!strcmp(key, "BSD Name")) return n->bsd ? alloc_str(n->bsd) : NULL;
	if (!strcmp(key, "Whole")) return n->has_whole ? (n->whole ? kCFBooleanTrue : kCFBooleanFalse) : NULL;
	if (!strcmp(key, "Leaf")) return n->has_leaf ? (n->leaf ? kCFBooleanTrue : kCFBooleanFalse) : NULL;
	return NULL;
}

static kern_return_t IORegistryEntryGetRegistryEntryID(io_registry_entry_t e, uint64_t *id)
{
	if (!e || e >= (unsigned int)nnodes) return -1;
	*id = nodes[e].id;
	return KERN_SUCCESS;
}

static int IOObjectGetClass(io_registry_entry_t e, io_name_t out)
{
	if (!e || e >= (unsigned int)nnodes) return -1;
	strcpy(out, nodes[e].cls);
	return KERN_SUCCESS;
}

static int IOObjectConformsTo(io_registry_entry_t e, const char *cls)
{
	const struct fake_node *n;
	if (!e || e >= (unsigned int)nnodes) return 0;
	n = &nodes[e];
	if (!strcmp(n->cls, cls)) return 1;
	if (n->conforms && strstr(n->conforms, cls) != NULL) return 1;
	return 0;
}

static int IOObjectIsEqualTo(io_registry_entry_t a, io_registry_entry_t b) { return a == b; }
static kern_return_t IOObjectRetain(io_registry_entry_t e) { (void)e; return KERN_SUCCESS; }
static kern_return_t IOObjectRelease(io_registry_entry_t e)
{
	if (e >= 0x10000 && e < 0x10000 + MAX_ITERS) {
		assert(iters[e - 0x10000].used);
		iters[e - 0x10000].used = 0;
	}
	return KERN_SUCCESS;
}

static io_iterator_t alloc_iter(void)
{
	int i;
	for (i = 1; i < MAX_ITERS; i++) {
		if (!iters[i].used) {
			memset(&iters[i], 0, sizeof(iters[i]));
			iters[i].used = 1;
			return (io_iterator_t)(0x10000 + i);
		}
	}
	assert(0);
	return 0;
}

static struct fake_iter *get_iter(io_iterator_t it)
{
	assert(it > 0x10000 && it < 0x10000 + MAX_ITERS && iters[it - 0x10000].used);
	return &iters[it - 0x10000];
}

static kern_return_t IORegistryEntryGetParentIterator(io_registry_entry_t e, int plane, io_iterator_t *it)
{
	int i;
	struct fake_iter *fi;
	(void)plane;
	if (!e || e >= (unsigned int)nnodes) return -1;
	*it = alloc_iter();
	fi = get_iter(*it);
	for (i = 0; i < nodes[e].nparents; i++)
		fi->items[fi->count++] = nodes[e].parents[i];
	return KERN_SUCCESS;
}

static kern_return_t IORegistryEntryGetChildIterator(io_registry_entry_t e, int plane, io_iterator_t *it)
{
	int i;
	struct fake_iter *fi;
	(void)plane;
	if (!e || e >= (unsigned int)nnodes) return -1;
	*it = alloc_iter();
	fi = get_iter(*it);
	for (i = 0; i < nodes[e].nchildren; i++)
		fi->items[fi->count++] = nodes[e].children[i];
	return KERN_SUCCESS;
}

static io_registry_entry_t IOIteratorNext(io_iterator_t it)
{
	struct fake_iter *fi = get_iter(it);
	if (fi->pos >= fi->count) return IO_OBJECT_NULL;
	return fi->items[fi->pos++];
}

static int IOIteratorIsValid(io_iterator_t it) { (void)get_iter(it); return 1; }

static CFMutableDictionaryRef IOBSDNameMatching(int port, unsigned int opts, const char *bsd)
{
	(void)port; (void)opts;
	match_by_bsd = 1;
	strncpy(match_bsd, bsd, sizeof(match_bsd) - 1);
	return (CFMutableDictionaryRef)1;
}

static CFMutableDictionaryRef IORegistryEntryIDMatching(uint64_t id)
{
	match_by_bsd = 0;
	match_id = (unsigned int)id;
	return (CFMutableDictionaryRef)2;
}

static kern_return_t IOServiceGetMatchingServices(int port, CFMutableDictionaryRef match, io_iterator_t *it)
{
	int i;
	struct fake_iter *fi;
	(void)port; (void)match;
	*it = alloc_iter();
	fi = get_iter(*it);
	for (i = 1; i < nnodes; i++) {
		if (match_by_bsd && nodes[i].bsd && !strcmp(nodes[i].bsd, match_bsd))
			fi->items[fi->count++] = (unsigned int)i;
	}
	return KERN_SUCCESS;
}

static io_service_t IOServiceGetMatchingService(int port, CFMutableDictionaryRef match)
{
	int i;
	(void)port; (void)match;
	for (i = 1; i < nnodes; i++) {
		if (nodes[i].id == match_id) return (io_service_t)i;
	}
	return IO_OBJECT_NULL;
}

static unsigned int find_bsd(const char *path, int *is_raw)
{
	const char *bsd = NULL;
	int i;
	if (!strncmp(path, "/dev/rdisk", 10)) { bsd = path + 6; *is_raw = 1; }
	else if (!strncmp(path, "/dev/disk", 9)) { bsd = path + 5; *is_raw = 0; }
	else return 0;
	for (i = 1; i < nnodes; i++) {
		if (nodes[i].bsd && !strcmp(nodes[i].bsd, bsd)) return (unsigned int)i;
	}
	return 0;
}

static uid_t fake_uid;

static uid_t fake_geteuid(void)
{
	return fake_uid;
}

static int fake_open(const char *path, int flags, ...)
{
	int is_raw = 0, i;
	unsigned int n = find_bsd(path, &is_raw);
	if (!n) { errno = ENOENT; return -1; }
	if ((flags & O_EXLOCK) && fail_exlock_count > 0) {
		fail_exlock_count--;
		errno = fail_exlock_errno;
		return -1;
	}
	for (i = 3; i < MAX_FDS; i++) {
		if (!fds[i].used) {
			fds[i].used = 1;
			fds[i].flags = flags;
			fds[i].node = n;
			fds[i].is_raw = is_raw;
			/* platform: on 10.9.5 a partitioned whole disk was admitted, and read, once it was open read-write (CI run
			 * 51843749903, Erase job 160287880913, case 85): modelled as that open making it look like a leaf */
			if ((flags & O_ACCMODE) == O_RDWR && nodes[n].whole) nodes[n].leaf = 1;
			return i;
		}
	}
	assert(0);
	return -1;
}

static int fake_close(int fd)
{
	assert(fd >= 3 && fd < MAX_FDS && fds[fd].used);
	fds[fd].used = 0;
	return 0;
}

static int fake_fstat(int fd, struct stat *st)
{
	const struct fake_node *n;
	if (fd < 3 || fd >= MAX_FDS || !fds[fd].used) { errno = EBADF; return -1; }
	n = &nodes[fds[fd].node];
	memset(st, 0, sizeof(*st));
	st->st_mode = fd_is_file ? S_IFREG : fds[fd].is_raw ? S_IFCHR : S_IFBLK;
	st->st_rdev = fake_makedev(n->maj, n->min);
	return 0;
}

static int fake_lstat(const char *path, struct stat *st)
{
	int is_raw = 0;
	unsigned int n = find_bsd(path, &is_raw);
	if (!n) { errno = ENOENT; return -1; }
	memset(st, 0, sizeof(*st));
	st->st_mode = is_raw ? S_IFCHR : S_IFBLK;
	st->st_rdev = fake_makedev(nodes[n].maj, nodes[n].min);
	return 0;
}

static int fake_fcntl(int fd, int cmd, ...)
{
	if (fd < 3 || fd >= MAX_FDS || !fds[fd].used) { errno = EBADF; return -1; }
	assert(cmd == F_GETFL);
	return fds[fd].flags;
}

static int fake_ioctl(int fd, unsigned long req, void *arg)
{
	const struct fake_node *n;
	if (fd < 3 || fd >= MAX_FDS || !fds[fd].used) { errno = EBADF; return -1; }
	n = &nodes[fds[fd].node];
	if (req == _IOR('d', 73, uint64_t)) { *(uint64_t *)arg = n->base; return 0; }
	if (req == FAKE_DKIOCGETBLOCKSIZE) { *(uint32_t *)arg = n->logical_block; return 0; }
	if (req == FAKE_DKIOCGETBLOCKCOUNT) { *(uint64_t *)arg = (uint64_t)n->size / n->logical_block; return 0; }
	if (req == FAKE_DKIOCGETPHYSICALBLOCKSIZE) {
		if (n->no_phys_ioctl) {
			errno = n->phys_ioctl_errno ? n->phys_ioctl_errno : ENOTTY;
			return -1;
		}
		*(uint32_t *)arg = n->physical_block;
		return 0;
	}
	if (req == DKIOCSYNCHRONIZECACHE) {
		cache_calls++;
		errno = cache_errno;
		return cache_errno ? -1 : 0;
	}
	errno = ENOTTY;
	return -1;
}

static ssize_t fake_pread(int fd, void *buf, size_t n, off_t off)
{
	(void)fd; (void)off;
	/* Zeroed GPT sectors mean media_gpt_slice_usable returns 0 unless mocked. */
	memset(buf, 0, n);
	return (ssize_t)n;
}

static int fake_statfs(const char *path, struct fake_statfs *out)
{
	assert(!strcmp(path, "/"));
	if (!root_mount.f_mntfromname[0]) { errno = ENOENT; return -1; }
	*out = root_mount;
	return 0;
}

static int fake_getfsstat(struct fake_statfs *buf, int bufsize, int flags)
{
	int cap = bufsize / (int)sizeof(*buf);
	int n = nmounts < cap ? nmounts : cap;
	(void)flags;
	if (n > 0) memcpy(buf, mounts, (size_t)n * sizeof(*buf));
	return n;
}

static int fake_nanosleep(const struct timespec *req, struct timespec *rem)
{
	(void)rem;
	assert(req && req->tv_sec == 0 && req->tv_nsec == 100000000L);
	sleep_calls++;
	return 0;
}

static int fake_ftruncate(int fd, off_t len) { (void)fd; (void)len; return 0; }
static int pwrite_fd, pwrite_calls, fsync_calls;
static uint64_t pwrite_bytes, pwrite_end;
static ssize_t fake_pwrite(int fd, const void *buf, size_t n, off_t off)
{
	size_t i;
	assert(fd >= 3 && fd < MAX_FDS && fds[fd].used && (fds[fd].flags & O_ACCMODE) == O_RDWR);
	for (i = 0; i < n; i++) assert(((const unsigned char *)buf)[i] == 0);
	pwrite_fd = fd;
	pwrite_calls++;
	pwrite_bytes += n;
	if ((uint64_t)off + n > pwrite_end) pwrite_end = (uint64_t)off + n;
	return (ssize_t)n;
}
static int fake_fsync(int fd)
{
	assert(fd == pwrite_fd);
	fsync_calls++;
	if (fsync_errno) { errno = fsync_errno; return -1; }
	return 0;
}
static int fake_gpt_usable = 1;
static int fake_media_gpt_slice_usable(const unsigned char *h, const unsigned char *t,
    uint32_t s, uint64_t sectors, uint64_t off, uint64_t len)
{
	(void)h; (void)t; (void)s; (void)sectors; (void)off; (void)len;
	return fake_gpt_usable;
}

#define open fake_open
#define close fake_close
#define fstat fake_fstat
#define lstat fake_lstat
#define fcntl fake_fcntl
#define ioctl fake_ioctl
#define pread fake_pread
#define statfs fake_statfs
#define getfsstat fake_getfsstat
#define nanosleep fake_nanosleep
#define ftruncate fake_ftruncate
#define pwrite fake_pwrite
#define fsync fake_fsync
#define media_gpt_slice_usable fake_media_gpt_slice_usable
#define geteuid fake_geteuid
#ifdef stderr
#undef stderr
#endif
#define stderr fake_stderr
#include "media-darwin-body.h"
#undef open
#undef close
#undef fstat
#undef lstat
#undef fcntl
#undef ioctl
#undef pread
#undef statfs
#undef getfsstat
#undef nanosleep
#undef ftruncate
#undef pwrite
#undef fsync
#undef media_gpt_slice_usable
#undef geteuid
#undef stderr

static void setup_boot_disk(void)
{
	unsigned int prov = add_node("IOAHCIBlockStorageDevice", "IOBlockStorageDevice", NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	unsigned int drv = add_node("IOBlockStorageDriver", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	unsigned int whole = add_node("IOMedia", NULL, "disk0", 1, 0, 10000 * 512, 1, 0, 0, 512, 512);
	unsigned int gpt = add_node("IOGUIDPartitionScheme", "IOPartitionScheme", NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	unsigned int root = add_node("IOMedia", NULL, "disk0s2", 1, 2, 4000 * 512, 0, 1, 100 * 512, 512, 512);
	unsigned int data = add_node("IOMedia", NULL, "disk0s3", 1, 3, 4000 * 512, 0, 1, 4100 * 512, 512, 512);
	link_parent(drv, prov);
	link_parent(whole, drv);
	link_parent(gpt, whole);
	link_parent(root, gpt);
	link_parent(data, gpt);
	set_root("hfs", "/dev/disk0s2", FAKE_MNT_LOCAL | FAKE_MNT_JOURNALED, (int32_t)fake_makedev(1, 2));
	add_mount("hfs", "/dev/disk0s2", "/", FAKE_MNT_LOCAL | FAKE_MNT_JOURNALED, (int32_t)fake_makedev(1, 2));
}

static void add_disk_with_slice(const char *prov_cls, const char *scheme_cls,
    const char *whole_bsd, const char *slice_bsd, int maj, uint32_t lblock, uint32_t pblock)
{
	unsigned int prov = add_node(prov_cls, "IOBlockStorageDevice", NULL, 0, 0, 0, -1, -1, 0, lblock, pblock);
	unsigned int drv = add_node("IOBlockStorageDriver", NULL, NULL, 0, 0, 0, -1, -1, 0, lblock, pblock);
	unsigned int whole = add_node("IOMedia", NULL, whole_bsd, maj, 0, 1000 * (int64_t)lblock, 1, 0, 0, lblock, pblock);
	unsigned int scheme = add_node(scheme_cls, "IOPartitionScheme", NULL, 0, 0, 0, -1, -1, 0, lblock, pblock);
	unsigned int slice = add_node("IOMedia", NULL, slice_bsd, maj, 1, 800 * (int64_t)lblock, 0, 1, 100 * (uint64_t)lblock, lblock, pblock);
	link_parent(drv, prov);
	link_parent(whole, drv);
	link_parent(scheme, whole);
	link_parent(slice, scheme);
}

static void test_admits_usb_and_dmg_transports(void)
{
	int fd;
	struct media_binding b;

	reset_world();
	setup_boot_disk();
	add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk1", "disk1s1", 2, 512, 512);
	add_disk_with_slice("IOHDIXHDDrive", "IOGUIDPartitionScheme", "disk2", "disk2s1", 3, 512, 512);

	fd = media_darwin_open_formatter("/dev/rdisk1s1");
	assert(fd >= 3);
	assert(media_darwin_bind(fd, "/dev/rdisk1s1", &b));
	assert(media_darwin_recheck(fd, "/dev/rdisk1s1", &b));
	assert(b.is_gpt == 1 && b.logical_block == 512 && b.physical_block == 512);
	fake_close(fd);

	fd = media_darwin_open_formatter("/dev/disk2s1");
	assert(fd >= 3);
	assert(media_darwin_bind(fd, "/dev/disk2s1", &b));
	assert(media_darwin_recheck(fd, "/dev/disk2s1", &b));
	fake_close(fd);
}

static void test_admits_mbr_apm_partitionless(void)
{
	int fd;
	char err[512];
	struct media_binding b;
	unsigned int prov, drv, whole;

	reset_world();
	setup_boot_disk();
	add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOFDiskPartitionScheme", "disk1", "disk1s1", 2, 512, 512);
	add_disk_with_slice("IOHDIXHDDrive", "IOApplePartitionScheme", "disk2", "disk2s1", 3, 512, 512);

	prov = add_node("IOHDIXHDDrive", "IOBlockStorageDevice", NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	drv = add_node("IOBlockStorageDriver", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	whole = add_node("IOMedia", NULL, "disk3", 4, 0, 1000 * 512, 1, 1, 0, 512, 512);
	link_parent(drv, prov);
	link_parent(whole, drv);

	fd = media_darwin_open_formatter("/dev/rdisk1s1");
	assert(fd >= 3 && media_darwin_bind(fd, "/dev/rdisk1s1", &b) && b.is_gpt == 0);
	fake_close(fd);

	fd = media_darwin_open_formatter("/dev/rdisk2s1");
	assert(fd >= 3 && media_darwin_bind(fd, "/dev/rdisk2s1", &b) && b.is_gpt == 0);
	fake_close(fd);

	fd = media_darwin_open_formatter("/dev/rdisk3");
	assert(fd >= 3 && media_darwin_bind(fd, "/dev/rdisk3", &b) && b.is_gpt == 0 && b.scheme == 0);
	assert(media_darwin_recheck(fd, "/dev/rdisk3", &b));
	fake_close(fd);

	reset_stderr();
	assert(media_darwin_open_formatter("/dev/rdisk1") == -1);
	read_stderr(err, sizeof(err));
	assert(strstr(err, "whole disk has partitions") != NULL);

	reset_stderr();
	fake_gpt_usable = 0;
	add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk4", "disk4s1", 5, 512, 512);
	assert(media_darwin_open_formatter("/dev/rdisk4s1") == -1 && errno == ERANGE);
	/* MBR slice still succeeds when usable_gpt_slice returns 0. */
	fd = media_darwin_open_formatter("/dev/rdisk1s1");
	assert(fd >= 3 && media_darwin_bind(fd, "/dev/rdisk1s1", &b) && b.is_gpt == 0);
	fake_close(fd);
	fake_gpt_usable = 1;
}

static void test_admits_4k_sectors(void)
{
	int fd;
	struct media_binding b, bad;

	reset_world();
	setup_boot_disk();
	add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk1", "disk1s1", 2, 4096, 4096);
	add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk2", "disk2s1", 3, 512, 4096);
	add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk3", "disk3s1", 4, 1536, 1536);

	fd = media_darwin_open_formatter("/dev/rdisk1s1");
	assert(fd >= 3);
	assert(media_darwin_bind(fd, "/dev/rdisk1s1", &b));
	assert(b.logical_block == 4096 && b.physical_block == 4096);
	assert(media_darwin_recheck(fd, "/dev/rdisk1s1", &b));
	bad = b; bad.logical_block = 512;
	assert(!media_darwin_recheck(fd, "/dev/rdisk1s1", &bad));
	bad = b; bad.physical_block = 512;
	assert(!media_darwin_recheck(fd, "/dev/rdisk1s1", &bad));
	bad = b; bad.is_gpt = 0;
	assert(!media_darwin_recheck(fd, "/dev/rdisk1s1", &bad));
	fake_close(fd);

	fd = media_darwin_open_formatter("/dev/rdisk2s1");
	assert(fd >= 3 && media_darwin_bind(fd, "/dev/rdisk2s1", &b));
	assert(b.logical_block == 512 && b.physical_block == 4096);
	fake_close(fd);

	assert(media_darwin_open_formatter("/dev/rdisk3s1") == -1);

	/* Physical block size ioctl fallback (ENOTTY/ENOTSUP) and hard failures (EIO, invalid size). */
	{
		unsigned int s_enotty, s_enotsup, s_eio, s_badphys;
		char err[512];

		add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk4", "disk4s1", 5, 4096, 0);
		s_enotty = find_bsd("/dev/rdisk4s1", &(int){0});
		nodes[s_enotty].no_phys_ioctl = 1;
		nodes[s_enotty].phys_ioctl_errno = ENOTTY;
		fd = media_darwin_open_formatter("/dev/rdisk4s1");
		assert(fd >= 3 && media_darwin_bind(fd, "/dev/rdisk4s1", &b));
		assert(b.logical_block == 4096 && b.physical_block == 4096);
		assert(media_darwin_recheck(fd, "/dev/rdisk4s1", &b));
		fake_close(fd);

		add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk5", "disk5s1", 6, 512, 0);
		s_enotsup = find_bsd("/dev/rdisk5s1", &(int){0});
		nodes[s_enotsup].no_phys_ioctl = 1;
		nodes[s_enotsup].phys_ioctl_errno = ENOTSUP;
		fd = media_darwin_open_formatter("/dev/rdisk5s1");
		assert(fd >= 3 && media_darwin_bind(fd, "/dev/rdisk5s1", &b));
		assert(b.logical_block == 512 && b.physical_block == 512);
		fake_close(fd);

		add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk6", "disk6s1", 7, 512, 0);
		s_eio = find_bsd("/dev/rdisk6s1", &(int){0});
		nodes[s_eio].no_phys_ioctl = 1;
		nodes[s_eio].phys_ioctl_errno = EIO;
		reset_stderr();
		errno = 0;
		assert(media_darwin_open_formatter("/dev/rdisk6s1") == -1 && errno == EIO);
		read_stderr(err, sizeof(err));
		assert(strstr(err, "physical sector size") != NULL);
		reset_stderr();
		fd = fake_open("/dev/rdisk6s1", O_RDWR | O_NOFOLLOW);
		assert(fd >= 3 && !media_darwin_bind(fd, "/dev/rdisk6s1", &b));
		read_stderr(err, sizeof(err));
		assert(strstr(err, "physical sector size") != NULL);
		fake_close(fd);

		add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk7", "disk7s1", 8, 512, 1536);
		s_badphys = find_bsd("/dev/rdisk7s1", &(int){0});
		assert(s_badphys);
		reset_stderr();
		errno = 0;
		assert(media_darwin_open_formatter("/dev/rdisk7s1") == -1 && errno == ENOTSUP);
		read_stderr(err, sizeof(err));
		assert(strstr(err, "unsupported physical sector size 1536") != NULL);
		reset_stderr();
		fd = fake_open("/dev/rdisk7s1", O_RDWR | O_NOFOLLOW);
		assert(fd >= 3 && !media_darwin_bind(fd, "/dev/rdisk7s1", &b));
		read_stderr(err, sizeof(err));
		assert(strstr(err, "unsupported physical sector size 1536") != NULL);
		fake_close(fd);
	}
}

static void test_refuses_root_allows_sibling_data_partition(void)
{
	int fd;
	char err[512];
	struct media_binding b;
	unsigned int cs_phys, cs_grp, cs_log, cs_lv;
	unsigned int prov, drv, whole, gpt, root, sib;

	reset_world();
	setup_boot_disk();

	reset_stderr();
	assert(media_darwin_open_formatter("/dev/rdisk0s2") == -1);
	read_stderr(err, sizeof(err));
	assert(strstr(err, "startup volume") != NULL);

	reset_stderr();
	assert(media_darwin_open_formatter("/dev/rdisk0") == -1);
	read_stderr(err, sizeof(err));
	assert(strstr(err, "startup volume") != NULL);

	fd = media_darwin_open_formatter("/dev/rdisk0s3");
	assert(fd >= 3 && media_darwin_bind(fd, "/dev/rdisk0s3", &b));
	fake_close(fd);

	/* FileVault 2 (CoreStorage) as /: backing slice and whole disk refused, sibling allowed. */
	reset_world();
	prov = add_node("IOAHCIBlockStorageDevice", "IOBlockStorageDevice", NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	drv = add_node("IOBlockStorageDriver", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	whole = add_node("IOMedia", NULL, "disk0", 1, 0, 10000 * 512, 1, 0, 0, 512, 512);
	gpt = add_node("IOGUIDPartitionScheme", "IOPartitionScheme", NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	root = add_node("IOMedia", NULL, "disk0s2", 1, 2, 4000 * 512, 0, 1, 100 * 512, 512, 512);
	sib = add_node("IOMedia", NULL, "disk0s3", 1, 3, 4000 * 512, 0, 1, 4100 * 512, 512, 512);
	cs_phys = add_node("CoreStoragePhysical", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	cs_grp = add_node("CoreStorageGroup", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	cs_log = add_node("CoreStorageLogical", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	cs_lv = add_node("IOMedia", NULL, "disk1", 2, 0, 4000 * 512, 1, 1, 0, 512, 512);
	link_parent(drv, prov);
	link_parent(whole, drv);
	link_parent(gpt, whole);
	link_parent(root, gpt);
	link_parent(sib, gpt);
	link_parent(cs_phys, root);
	link_parent(cs_grp, cs_phys);
	link_parent(cs_log, cs_grp);
	link_parent(cs_lv, cs_log);
	set_root("hfs", "/dev/disk1", FAKE_MNT_LOCAL | FAKE_MNT_JOURNALED, (int32_t)fake_makedev(2, 0));
	add_mount("hfs", "/dev/disk1", "/", FAKE_MNT_LOCAL | FAKE_MNT_JOURNALED, (int32_t)fake_makedev(2, 0));

	reset_stderr();
	assert(media_darwin_open_formatter("/dev/rdisk0s2") == -1);
	read_stderr(err, sizeof(err));
	assert(strstr(err, "startup volume") != NULL);

	reset_stderr();
	assert(media_darwin_open_formatter("/dev/rdisk0") == -1);
	read_stderr(err, sizeof(err));
	assert(strstr(err, "startup volume") != NULL);

	fd = media_darwin_open_formatter("/dev/rdisk0s3");
	assert(fd >= 3 && media_darwin_bind(fd, "/dev/rdisk0s3", &b));
	fake_close(fd);
}

static void test_mount_overlap_ignores_virtual_protects_corestorage(void)
{
	int fd;
	char err[512];
	unsigned int cs_phys, cs_grp, cs_log, cs_lv;
	unsigned int r_prov1, r_drv1, r_w1, r_s1, r_m1;
	unsigned int r_prov2, r_drv2, r_w2, r_s2, r_m2, r_sib;
	unsigned int raid_mem1, raid_mem2, raid_set, raid_lv;

	reset_world();
	setup_boot_disk();
	add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk1", "disk1s1", 2, 512, 512);

	/* Virtual, network, mtmfs, and non-/dev/disk* FUSE mounts must be ignored. */
	add_mount("smbfs", "//user@host/share", "/Volumes/smb", 0, 0);
	add_mount("nfs", "host:/export", "/Volumes/nfs", 0, 0);
	add_mount("mtmfs", "localhost:/backups", "/Volumes/MobileBackups", FAKE_MNT_LOCAL, 0);
	add_mount("devfs", "devfs", "/dev", FAKE_MNT_LOCAL, 0);
	add_mount("autofs", "map auto_home", "/home", 0, 0);
	add_mount("osxfuse", "sshfs#user@host:/", "/Volumes/ssh", FAKE_MNT_LOCAL, 0);
	add_mount("osxfuse", "osxfuse0", "/Volumes/virt", 0, 0);

	fd = fake_open("/dev/rdisk1s1", O_RDONLY | O_NOFOLLOW);
	/* With journaled HFS mounted, media_darwin_mount_overlap stays conservative
	 * (MEDIA_UNKNOWN for external journals), while mount_overlap(..., 0) used
	 * after O_EXLOCK ignores all virtual/network/non-disk mounts. */
	assert(media_darwin_mount_overlap(fd, "/dev/rdisk1s1") == MEDIA_UNKNOWN);
	assert(mount_overlap(fd, "/dev/rdisk1s1", 0) == MEDIA_DISJOINT);
	fake_close(fd);
	fd = media_darwin_open_formatter("/dev/rdisk1s1");
	assert(fd >= 3);
	fake_close(fd);

	/* Without MNT_JOURNALED, media_darwin_mount_overlap itself returns MEDIA_DISJOINT. */
	mounts[0].f_flags &= ~FAKE_MNT_JOURNALED;
	fd = fake_open("/dev/rdisk1s1", O_RDONLY | O_NOFOLLOW);
	assert(media_darwin_mount_overlap(fd, "/dev/rdisk1s1") == MEDIA_DISJOINT);
	fake_close(fd);

	/* Every /dev/disk* mount protects its extent regardless of f_fstypename. */
	{
		const char *types[] = { "msdos", "exfat", "ntfs", "macfuse_ext4" };
		size_t i;
		for (i = 0; i < sizeof(types) / sizeof(types[0]); i++) {
			reset_world();
			setup_boot_disk();
			add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk1", "disk1s1", 2, 512, 512);
			add_mount(types[i], "/dev/disk1s1", "/Volumes/t", FAKE_MNT_LOCAL, 0);
			fd = fake_open("/dev/rdisk1s1", O_RDONLY | O_NOFOLLOW);
			assert(media_darwin_mount_overlap(fd, "/dev/rdisk1s1") == MEDIA_OVERLAP);
			fake_close(fd);
		}
	}

	/* CoreStorage physical backing extent protects backing slice & whole disk, allows sibling. */
	reset_world();
	setup_boot_disk();
	r_prov1 = add_node("IOAHCIBlockStorageDevice", "IOBlockStorageDevice", NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	r_drv1 = add_node("IOBlockStorageDriver", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	r_w1 = add_node("IOMedia", NULL, "disk2", 3, 0, 1000 * 512, 1, 0, 0, 512, 512);
	r_s1 = add_node("IOGUIDPartitionScheme", "IOPartitionScheme", NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	r_m1 = add_node("IOMedia", NULL, "disk2s2", 3, 2, 400 * 512, 0, 1, 100 * 512, 512, 512);
	r_sib = add_node("IOMedia", NULL, "disk2s3", 3, 3, 400 * 512, 0, 1, 500 * 512, 512, 512);
	link_parent(r_drv1, r_prov1);
	link_parent(r_w1, r_drv1);
	link_parent(r_s1, r_w1);
	link_parent(r_m1, r_s1);
	link_parent(r_sib, r_s1);

	cs_phys = add_node("CoreStoragePhysical", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	cs_grp = add_node("CoreStorageGroup", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	cs_log = add_node("CoreStorageLogical", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	cs_lv = add_node("IOMedia", NULL, "disk3", 4, 0, 400 * 512, 1, 1, 0, 512, 512);
	link_parent(cs_phys, r_m1);
	link_parent(cs_grp, cs_phys);
	link_parent(cs_log, cs_grp);
	link_parent(cs_lv, cs_log);
	add_mount("hfs", "/dev/disk3", "/Volumes/fv", FAKE_MNT_LOCAL, (int32_t)fake_makedev(4, 0));

	fd = fake_open("/dev/rdisk2s2", O_RDONLY | O_NOFOLLOW);
	assert(media_darwin_mount_overlap(fd, "/dev/rdisk2s2") == MEDIA_OVERLAP);
	fake_close(fd);
	reset_stderr();
	errno = 0;
	assert(media_darwin_open_formatter("/dev/rdisk2s2") == -1 && errno == EBUSY);
	read_stderr(err, sizeof(err));
	assert(strstr(err, "mounted") != NULL);
	fd = fake_open("/dev/rdisk2", O_RDONLY | O_NOFOLLOW);
	assert(media_darwin_mount_overlap(fd, "/dev/rdisk2") == MEDIA_OVERLAP);
	fake_close(fd);
	fd = fake_open("/dev/rdisk2s3", O_RDONLY | O_NOFOLLOW);
	assert(mount_overlap(fd, "/dev/rdisk2s3", 0) == MEDIA_DISJOINT);
	fake_close(fd);
	fd = media_darwin_open_formatter("/dev/rdisk2s3");
	assert(fd >= 3);
	fake_close(fd);

	/* AppleRAID mirror backing extents protect both member slices. */
	r_prov2 = add_node("IOSCSIPeripheralDeviceType00", "IOBlockStorageDevice", NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	r_drv2 = add_node("IOBlockStorageDriver", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	r_w2 = add_node("IOMedia", NULL, "disk4", 5, 0, 1000 * 512, 1, 0, 0, 512, 512);
	r_s2 = add_node("IOGUIDPartitionScheme", "IOPartitionScheme", NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	r_m2 = add_node("IOMedia", NULL, "disk4s2", 5, 2, 400 * 512, 0, 1, 100 * 512, 512, 512);
	link_parent(r_drv2, r_prov2);
	link_parent(r_w2, r_drv2);
	link_parent(r_s2, r_w2);
	link_parent(r_m2, r_s2);
	raid_mem1 = add_node("AppleRAIDMember", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	raid_mem2 = add_node("AppleRAIDMember", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	raid_set = add_node("AppleRAIDMirrorSet", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
	raid_lv = add_node("IOMedia", NULL, "disk5", 6, 0, 400 * 512, 1, 1, 0, 512, 512);
	link_parent(raid_mem1, r_sib);
	link_parent(raid_mem2, r_m2);
	link_parent(raid_set, raid_mem1);
	link_parent(raid_set, raid_mem2);
	link_parent(raid_lv, raid_set);
	add_mount("hfs", "/dev/disk5", "/Volumes/raid", FAKE_MNT_LOCAL, (int32_t)fake_makedev(6, 0));

	fd = fake_open("/dev/rdisk2s3", O_RDONLY | O_NOFOLLOW);
	assert(media_darwin_mount_overlap(fd, "/dev/rdisk2s3") == MEDIA_OVERLAP);
	fake_close(fd);
	fd = fake_open("/dev/rdisk4s2", O_RDONLY | O_NOFOLLOW);
	assert(media_darwin_mount_overlap(fd, "/dev/rdisk4s2") == MEDIA_OVERLAP);
	fake_close(fd);
	reset_stderr();
	errno = 0;
	assert(media_darwin_open_formatter("/dev/rdisk4s2") == -1 && errno == EBUSY);
	read_stderr(err, sizeof(err));
	assert(strstr(err, "mounted") != NULL);

	/* Partitioned AppleRAID mounted slice (disk8s2 -> GPT -> disk8 -> AppleRAIDMirrorSet). */
	{
		unsigned int p_mem1, p_mem2, p_set, p_whole, p_gpt, p_slice;
		reset_world();
		setup_boot_disk();
		r_prov1 = add_node("IOAHCIBlockStorageDevice", "IOBlockStorageDevice", NULL, 0, 0, 0, -1, -1, 0, 512, 512);
		r_drv1 = add_node("IOBlockStorageDriver", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
		r_w1 = add_node("IOMedia", NULL, "disk2", 3, 0, 1000 * 512, 1, 0, 0, 512, 512);
		r_s1 = add_node("IOGUIDPartitionScheme", "IOPartitionScheme", NULL, 0, 0, 0, -1, -1, 0, 512, 512);
		r_m1 = add_node("IOMedia", NULL, "disk2s2", 3, 2, 400 * 512, 0, 1, 100 * 512, 512, 512);
		r_sib = add_node("IOMedia", NULL, "disk2s3", 3, 3, 400 * 512, 0, 1, 500 * 512, 512, 512);
		link_parent(r_drv1, r_prov1);
		link_parent(r_w1, r_drv1);
		link_parent(r_s1, r_w1);
		link_parent(r_m1, r_s1);
		link_parent(r_sib, r_s1);
		r_prov2 = add_node("IOSCSIPeripheralDeviceType00", "IOBlockStorageDevice", NULL, 0, 0, 0, -1, -1, 0, 512, 512);
		r_drv2 = add_node("IOBlockStorageDriver", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
		r_w2 = add_node("IOMedia", NULL, "disk4", 5, 0, 1000 * 512, 1, 0, 0, 512, 512);
		r_s2 = add_node("IOGUIDPartitionScheme", "IOPartitionScheme", NULL, 0, 0, 0, -1, -1, 0, 512, 512);
		r_m2 = add_node("IOMedia", NULL, "disk4s2", 5, 2, 400 * 512, 0, 1, 100 * 512, 512, 512);
		link_parent(r_drv2, r_prov2);
		link_parent(r_w2, r_drv2);
		link_parent(r_s2, r_w2);
		link_parent(r_m2, r_s2);
		p_mem1 = add_node("AppleRAIDMember", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
		p_mem2 = add_node("AppleRAIDMember", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
		p_set = add_node("AppleRAIDMirrorSet", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
		p_whole = add_node("IOMedia", NULL, "disk8", 9, 0, 400 * 512, 1, 0, 0, 512, 512);
		p_gpt = add_node("IOGUIDPartitionScheme", "IOPartitionScheme", NULL, 0, 0, 0, -1, -1, 0, 512, 512);
		p_slice = add_node("IOMedia", NULL, "disk8s2", 9, 2, 300 * 512, 0, 1, 64 * 512, 512, 512);
		add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk9", "disk9s1", 10, 512, 512);
		link_parent(p_mem1, r_sib);
		link_parent(p_mem2, r_m2);
		link_parent(p_set, p_mem1);
		link_parent(p_set, p_mem2);
		link_parent(p_whole, p_set);
		link_parent(p_gpt, p_whole);
		link_parent(p_slice, p_gpt);
		add_mount("hfs", "/dev/disk8s2", "/Volumes/partraid", FAKE_MNT_LOCAL, (int32_t)fake_makedev(9, 2));

		fd = fake_open("/dev/rdisk2s3", O_RDONLY | O_NOFOLLOW);
		assert(media_darwin_mount_overlap(fd, "/dev/rdisk2s3") == MEDIA_OVERLAP);
		fake_close(fd);
		fd = fake_open("/dev/rdisk4s2", O_RDONLY | O_NOFOLLOW);
		assert(media_darwin_mount_overlap(fd, "/dev/rdisk4s2") == MEDIA_OVERLAP);
		fake_close(fd);
		fd = fake_open("/dev/rdisk2s2", O_RDONLY | O_NOFOLLOW);
		assert(mount_overlap(fd, "/dev/rdisk2s2", 0) == MEDIA_DISJOINT);
		fake_close(fd);
		/* Unrelated USB drive must still be admitted (not blocked with MEDIA_UNKNOWN). */
		fd = media_darwin_open_formatter("/dev/rdisk9s1");
		assert(fd >= 3);
		fake_close(fd);
	}

	/* Unresolved AppleRAID member must fail closed (MEDIA_UNKNOWN, not MEDIA_DISJOINT). */
	{
		unsigned int bad_mem = add_node("AppleRAIDMember", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
		unsigned int bad_set = add_node("AppleRAIDStripeSet", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
		unsigned int bad_lv = add_node("IOMedia", NULL, "disk6", 7, 0, 400 * 512, 1, 1, 0, 512, 512);
		unsigned int good_mem = add_node("AppleRAIDMember", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
		add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk7", "disk7s1", 8, 512, 512);
		link_parent(good_mem, r_m2);
		link_parent(bad_set, good_mem);
		link_parent(bad_set, bad_mem); /* dead-end member with no backing IOMedia */
		link_parent(bad_lv, bad_set);
		add_mount("hfs", "/dev/disk6", "/Volumes/badraid", FAKE_MNT_LOCAL, (int32_t)fake_makedev(7, 0));
		fd = fake_open("/dev/rdisk7s1", O_RDONLY | O_NOFOLLOW);
		assert(media_darwin_mount_overlap(fd, "/dev/rdisk7s1") == MEDIA_UNKNOWN);
		fake_close(fd);
	}
}

static void test_exlock_transient_retry(void)
{
	int fd;
	char err[512];

	reset_world();
	setup_boot_disk();
	add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk1", "disk1s1", 2, 512, 512);

	fail_exlock_count = 2;
	fail_exlock_errno = EAGAIN;
	fd = media_darwin_open_formatter("/dev/rdisk1s1");
	assert(fd >= 3 && sleep_calls == 2);
	fake_close(fd);

	sleep_calls = 0;
	fail_exlock_count = 1;
	fail_exlock_errno = EBUSY;
	fd = media_darwin_open_formatter("/dev/rdisk1s1");
	assert(fd >= 3 && sleep_calls == 1);
	fake_close(fd);

	reset_stderr();
	sleep_calls = 0;
	fail_exlock_count = 20;
	fail_exlock_errno = EACCES;
	errno = 0;
	assert(media_darwin_open_formatter("/dev/rdisk1s1") == -1);
	assert(errno == EACCES && sleep_calls == 0);

	reset_stderr();
	sleep_calls = 0;
	fail_exlock_count = 20;
	fail_exlock_errno = EAGAIN;
	errno = 0;
	assert(media_darwin_open_formatter("/dev/rdisk1s1") == -1);
	assert(errno == EBUSY && sleep_calls == 15);
	read_stderr(err, sizeof(err));
	assert(strstr(err, "busy") != NULL);
}

/* The ext4/NTFS/F2FS seam zeroes stale signatures once, through the admitted
 * writer, clamped to the slice: here the 2 MiB head covers the whole
 * 800-sector slice. */
static void test_formatter_file_wipes_first_writer_once(void)
{
	int fd;

	reset_world();
	setup_boot_disk();
	add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOFDiskPartitionScheme", "disk1", "disk1s1", 2, 512, 512);
	pwrite_calls = fsync_calls = 0;
	pwrite_bytes = pwrite_end = 0;

	fd = media_darwin_formatter_file("/dev/disk1s1", O_RDONLY, 0);
	assert(fd >= 3 && !pwrite_calls && !fsync_calls);
	fake_close(fd);

	fd = media_darwin_formatter_file("/dev/disk1s1", O_RDWR, 0);
	assert(fd >= 3 && fd == pwrite_fd);
	assert(pwrite_bytes == 800 * 512 && pwrite_end == 800 * 512 && fsync_calls == 1);
	fake_close(fd);

	fd = media_darwin_formatter_file("/dev/disk1s1", O_RDWR, 0);
	assert(fd >= 3 && pwrite_bytes == 800 * 512 && fsync_calls == 1);
	fake_close(fd);
}

/* spec: tools/media-darwin.c media_darwin_checker_file -- First Aid's checkers get the formatter's admission without its wipe:
 * read-only opens take no lock, read-write ones O_EXLOCK (and keep O_NONBLOCK) without retrying, and the startup volume or a mounted one is refused. */
static void reset_checker(void)
{
	memset(&checker_expected, 0, sizeof(checker_expected));
}

/* Whether the checker's seam refuses PATH with ERR and WHY on stderr, opening nothing it keeps */
static int refuses(const char *path, int flags, int err, const char *why)
{
	char msg[512];
	int i, open_fds = 0, fd;

	reset_stderr();
	errno = 0;
	fd = media_darwin_checker_file(path, flags, 0);
	if (fd != -1 || errno != err) {
		printf("%s: fd %d errno %d, want errno %d\n", path, fd, errno, err);
		return 0;
	}
	for (i = 3; i < MAX_FDS; i++) open_fds += fds[i].used;
	read_stderr(msg, sizeof(msg));
	if (open_fds || !strstr(msg, why)) {
		printf("%s: %d left open, said '%s', want '%s'\n", path, open_fds, msg, why);
		return 0;
	}
	return 1;
}

static void test_checker_file_admits_without_writing(void)
{
	int fd;
	char err[512];

	reset_world();
	setup_boot_disk();
	add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk1", "disk1s1", 2, 512, 512);
	pwrite_calls = fsync_calls = 0;
	setenv("LINUXFS_CHECKER_DEVICE", "/dev/rdisk1s1", 1);

	fd = media_darwin_checker_file("/dev/rdisk1s1", O_RDONLY, 0);
	assert(fd >= 3 && !(fds[fd].flags & (O_EXLOCK | O_NONBLOCK)) && (fds[fd].flags & O_NOFOLLOW));
	fake_close(fd);
	fd = media_darwin_checker_file("/dev/rdisk1s1", O_RDWR, 0);
	assert(fd >= 3 && (fds[fd].flags & O_EXLOCK) && (fds[fd].flags & O_NONBLOCK));
	fake_close(fd);
	assert(!pwrite_calls && !fsync_calls);

	errno = 0;
	assert(media_darwin_checker_file("/dev/rdisk1s1", O_RDWR | O_CREAT, 0600) == -1 && errno == EINVAL);

	reset_stderr();
	sleep_calls = 0;
	fail_exlock_count = 1;
	fail_exlock_errno = EAGAIN;
	errno = 0;
	assert(media_darwin_checker_file("/dev/rdisk1s1", O_RDWR, 0) == -1);
	assert(errno == EBUSY && sleep_calls == 0);
	read_stderr(err, sizeof(err));
	assert(strstr(err, "a linuxfs formatter or checker has it") != NULL);
	fail_exlock_count = 0;

	assert(refuses("/dev/rdisk0s2", O_RDONLY, EPERM, "not the device being checked"));
	setenv("LINUXFS_CHECKER_DEVICE", "/dev/rdisk0s2", 1);
	reset_checker();
	reset_stderr();
	errno = 0;
	assert(media_darwin_checker_file("/dev/rdisk0s2", O_RDONLY, 0) == -1 && errno == EBUSY);
	read_stderr(err, sizeof(err));
	assert(strstr(err, "startup volume") != NULL);

	setenv("LINUXFS_CHECKER_DEVICE", "/dev/rdisk1s1", 1);
	reset_checker();
	add_mount("macfuse_ext4", "/dev/disk1s1", "/Volumes/data", FAKE_MNT_LOCAL, (int32_t)fake_makedev(3, 1));
	reset_stderr();
	errno = 0;
	assert(media_darwin_checker_file("/dev/rdisk1s1", O_RDONLY, 0) == -1 && errno == EBUSY);
	read_stderr(err, sizeof(err));
	assert(strstr(err, "mounted") != NULL);
	assert(!pwrite_calls && !fsync_calls);
}

/* spec: .superpowers/sdd/2026-12-24-rename-format-ux/task-6-review.md Critical 1 -- one device, the one fsck_macfuse_<fs> names */
static void test_checker_file_opens_only_its_device(void)
{
	unsigned int n;
	int fd;

	reset_world();
	setup_boot_disk();
	add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk1", "disk1s1", 2, 512, 512);
	add_disk_with_slice("IOHDIXHDDrive", "IOGUIDPartitionScheme", "disk2", "disk2s1", 3, 512, 512);
	reset_checker();
	fake_uid = 0;

	unsetenv("LINUXFS_CHECKER_DEVICE");
	assert(refuses("/dev/rdisk1s1", O_RDONLY, EPERM, "not the device being checked"));
	assert(refuses("/private/tmp/file", O_RDWR, EPERM, "not the device being checked"));
	setenv("LINUXFS_CHECKER_DEVICE", "/dev/rdisk1s1", 1);
	assert(refuses("/dev/rdisk2s1", O_RDWR, EPERM, "not the device being checked"));
	assert(refuses("/dev/disk1s1", O_RDWR, EPERM, "not the device being checked"));
	assert(refuses("/private/tmp/file", O_RDWR, EPERM, "not the device being checked"));
	assert(refuses("/private/tmp/file", O_RDONLY, EPERM, "not the device being checked"));

	setenv("LINUXFS_CHECKER_DEVICE", "/private/tmp/file", 1);
	assert(refuses("/private/tmp/file", O_RDWR, EPERM, "not a disk"));
	assert(refuses("/private/tmp/file", O_RDONLY, EPERM, "not a disk"));
	fake_uid = 501;
	assert(refuses("/private/tmp/file", O_RDONLY, ENOENT, "cannot open"));
	assert(refuses("/private/tmp/other", O_RDONLY, EPERM, "not the device being checked"));

	fake_uid = 0;
	setenv("LINUXFS_CHECKER_DEVICE", "/dev/rdisk1s1", 1);
	fd = media_darwin_checker_file("/dev/rdisk1s1", O_RDONLY, 0);
	assert(fd >= 3);
	fake_close(fd);
	n = find_bsd("/dev/rdisk1s1", &fd);
	nodes[n].id += 1000;
	assert(refuses("/dev/rdisk1s1", O_RDWR, EBUSY, "device changed between opens"));
}

/* spec: .superpowers/sdd/2026-12-24-rename-format-ux/task-6-review.md Important 1 -- the formatter's leaf, layout and GPT checks */
static void test_checker_file_checks_the_layout(void)
{
	static const int modes[] = { O_RDONLY, O_RDWR };
	unsigned int prov, drv, whole, scheme, sib;
	size_t i;
	int fd;

	for (i = 0; i < 2; i++) {
		reset_world();
		setup_boot_disk();
		reset_checker();
		add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk1", "disk1s1", 2, 512, 512);
		prov = add_node("IOHDIXHDDrive", "IOBlockStorageDevice", NULL, 0, 0, 0, -1, -1, 0, 512, 512);
		drv = add_node("IOBlockStorageDriver", NULL, NULL, 0, 0, 0, -1, -1, 0, 512, 512);
		whole = add_node("IOMedia", NULL, "disk3", 4, 0, 1000 * 512, 1, 1, 0, 512, 512);
		link_parent(drv, prov);
		link_parent(whole, drv);

		setenv("LINUXFS_CHECKER_DEVICE", "/dev/rdisk3", 1);
		fd = media_darwin_checker_file("/dev/rdisk3", modes[i], 0);
		assert(fd >= 3);
		fake_close(fd);

		reset_checker();
		setenv("LINUXFS_CHECKER_DEVICE", "/dev/rdisk1", 1);
		assert(refuses("/dev/rdisk1", modes[i], ENOTSUP, "whole disk has partitions"));

		reset_checker();
		setenv("LINUXFS_CHECKER_DEVICE", "/dev/rdisk1s1", 1);
		fake_gpt_usable = 0;
		assert(refuses("/dev/rdisk1s1", modes[i], ERANGE, "partition table"));
		fake_gpt_usable = 1;

		scheme = nodes[find_bsd("/dev/rdisk1s1", &fd)].parents[0];
		sib = add_node("IOMedia", NULL, "disk1s2", 2, 2, 800 * 512, 0, 1, 200 * 512, 512, 512);
		link_parent(sib, scheme);
		reset_checker();
		assert(refuses("/dev/rdisk1s1", modes[i], EBUSY, "overlaps a sibling"));

		reset_world();
		setup_boot_disk();
		reset_checker();
		add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk1", "disk1s1", 2, 8192, 8192);
		assert(refuses("/dev/rdisk1s1", modes[i], ENOTSUP, "sector size"));
	}
	unsetenv("LINUXFS_CHECKER_DEVICE");
}

/* spec: tools/media-darwin.c media_darwin_flush -- a disk may lack the cache flush command, a regular file answers ENOTTY, any other error fails */
static void test_flush_reports_every_error_but_a_missing_command(void)
{
	static const struct { int file, sync, cache, want; } c[] = {
		{ 0, 0, 0, 0 }, { 0, 0, ENOTTY, 0 }, { 0, 0, ENOTSUP, 0 }, { 0, 0, EOPNOTSUPP, 0 },
		{ 0, 0, EIO, EIO }, { 0, 0, ENXIO, ENXIO }, { 0, 0, EINVAL, EINVAL }, { 0, EIO, 0, EIO },
		{ 1, 0, 0, 0 }, { 1, 0, ENOTTY, 0 }, { 1, 0, ENOTSUP, ENOTSUP }, { 1, 0, EOPNOTSUPP, EOPNOTSUPP },
		{ 1, 0, EIO, EIO }, { 1, EIO, ENOTTY, EIO },
	};
	size_t i;
	int fd, r;

	reset_world();
	setup_boot_disk();
	add_disk_with_slice("IOSCSIPeripheralDeviceType00", "IOGUIDPartitionScheme", "disk1", "disk1s1", 2, 512, 512);
	fd = fake_open("/dev/rdisk1s1", O_RDONLY);
	assert(fd >= 3);
	pwrite_fd = fd;
	for (i = 0; i < sizeof(c) / sizeof(c[0]); i++) {
		fd_is_file = c[i].file;
		fsync_errno = c[i].sync;
		cache_errno = c[i].cache;
		cache_calls = 0;
		errno = 0;
		r = media_darwin_flush(fd);
		if (r != (c[i].want ? -1 : 0) || (r && errno != c[i].want) || cache_calls != !c[i].sync) {
			printf("flush case %zu: %d errno %d, %d cache flushes\n", i, r, errno, cache_calls);
			assert(0);
		}
	}
	fd_is_file = fsync_errno = cache_errno = 0;
	fake_close(fd);
}

int main(void)
{
	test_admits_usb_and_dmg_transports();
	test_admits_mbr_apm_partitionless();
	test_admits_4k_sectors();
	test_refuses_root_allows_sibling_data_partition();
	test_mount_overlap_ignores_virtual_protects_corestorage();
	test_exlock_transient_retry();
	test_formatter_file_wipes_first_writer_once();
	test_checker_file_admits_without_writing();
	test_checker_file_opens_only_its_device();
	test_checker_file_checks_the_layout();
	test_flush_reports_every_error_but_a_missing_command();
	assert_no_iter_leaks();
	fclose(fake_stderr);
	puts("11 expanded media gate integration tests passed");
	return 0;
}
