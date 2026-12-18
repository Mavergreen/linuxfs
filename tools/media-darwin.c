#include "media-darwin.h"
#include "media-gpt.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* xnu-2422.115.4/bsd/sys/disk.h, not exported by the 10.9 SDK.
 * evidence/media-overlap-physical.txt: base and size match gpt -r show. */
#define MEDIA_GETBASE _IOR('d', 73, uint64_t)

enum { MOUNT_LIMIT = 256, NAME_LIMIT = 40 };

struct media_node {
	struct media_extent extent;
	uint64_t id, scheme, whole;
	dev_t rdev;
	int leaf;
};

static const char *disk_name(const char *path, int raw)
{
	const char *prefix = raw ? "/dev/rdisk" : "/dev/disk";
	const char *p;
	size_t n = strlen(prefix);

	if (strlen(path) >= NAME_LIMIT || strncmp(path, prefix, n) != 0)
		return NULL;
	p = path + n;
	for (;;) {
		if (*p < '0' || *p > '9') return NULL;
		do { p++; } while (*p >= '0' && *p <= '9');
		if (!*p) return path + n - 4;
		if (*p++ != 's') return NULL;
	}
}

static int number(io_registry_entry_t entry, CFStringRef key, int64_t *n)
{
	CFTypeRef v = IORegistryEntryCreateCFProperty(entry, key, NULL, 0);
	int ok = v && CFGetTypeID(v) == CFNumberGetTypeID() && CFNumberGetValue(v, kCFNumberSInt64Type, n);
	if (v) CFRelease(v);
	return ok;
}

static int bool_is(io_registry_entry_t entry, CFStringRef key, CFBooleanRef value)
{
	CFTypeRef v = IORegistryEntryCreateCFProperty(entry, key, NULL, 0);
	int ok = v == value;
	if (v) CFRelease(v);
	return ok;
}

static io_registry_entry_t unique_parent(io_registry_entry_t entry)
{
	io_iterator_t it;
	io_registry_entry_t p, extra;
	if (IORegistryEntryGetParentIterator(entry, kIOServicePlane, &it) != KERN_SUCCESS)
		return IO_OBJECT_NULL;
	p = IOIteratorNext(it);
	extra = IOIteratorNext(it);
	if (extra || !IOIteratorIsValid(it)) {
		if (p) IOObjectRelease(p);
		if (extra) IOObjectRelease(extra);
		p = IO_OBJECT_NULL;
	}
	IOObjectRelease(it);
	return p;
}

static int class_is(io_registry_entry_t entry, const char *expected)
{
	io_name_t actual;
	return entry && IOObjectGetClass(entry, actual) == KERN_SUCCESS && strcmp(actual, expected) == 0;
}

static io_service_t unique_media(const char *bsd)
{
	CFMutableDictionaryRef match = IOBSDNameMatching(kIOMasterPortDefault, 0, bsd);
	io_iterator_t it;
	io_service_t media, extra;
	if (!match || IOServiceGetMatchingServices(kIOMasterPortDefault, match, &it) != KERN_SUCCESS)
		return IO_OBJECT_NULL;
	media = IOIteratorNext(it);
	extra = IOIteratorNext(it);
	if (extra || !IOIteratorIsValid(it) || !class_is(media, "IOMedia")) {
		if (media) IOObjectRelease(media);
		if (extra) IOObjectRelease(extra);
		media = IO_OBJECT_NULL;
	}
	IOObjectRelease(it);
	return media;
}

static int extent(int fd, const char *path, struct media_node *n)
{
	struct stat st, node;
	const char *bsd;
	int raw;
	int64_t maj, min, bytes, capacity;
	uint64_t base, count;
	uint32_t block;
	io_registry_entry_t media, scheme = 0, whole = 0, driver = 0, provider = 0;
	int ok = 0;

	if (fstat(fd, &st) < 0 || lstat(path, &node) < 0 ||
	    (st.st_mode & S_IFMT) != (node.st_mode & S_IFMT) || st.st_rdev != node.st_rdev ||
	    !(S_ISCHR(st.st_mode) || S_ISBLK(st.st_mode))) return 0;
	raw = S_ISCHR(st.st_mode);
	bsd = disk_name(path, raw);
	if (!bsd || !(media = unique_media(bsd))) return 0;
	if (!number(media, CFSTR("BSD Major"), &maj) || !number(media, CFSTR("BSD Minor"), &min) ||
	    maj != major(st.st_rdev) || min != minor(st.st_rdev) ||
	    !number(media, CFSTR("Size"), &bytes) || bytes <= 0 ||
	    IORegistryEntryGetRegistryEntryID(media, &n->id) != KERN_SUCCESS) goto out;
	n->scheme = 0;
	if (bool_is(media, CFSTR("Whole"), kCFBooleanTrue)) {
		if (IOObjectRetain(media) != KERN_SUCCESS) goto out;
		whole = media;
	} else if (bool_is(media, CFSTR("Whole"), kCFBooleanFalse)) {
		scheme = unique_parent(media);
		if (!class_is(scheme, "IOGUIDPartitionScheme") ||
		    IORegistryEntryGetRegistryEntryID(scheme, &n->scheme) != KERN_SUCCESS || !n->scheme) goto out;
		whole = unique_parent(scheme);
		if (!class_is(whole, "IOMedia") || !bool_is(whole, CFSTR("Whole"), kCFBooleanTrue)) goto out;
	} else goto out;
	if (!number(whole, CFSTR("Size"), &capacity) || capacity < bytes ||
	    IORegistryEntryGetRegistryEntryID(whole, &n->whole) != KERN_SUCCESS) goto out;
	driver = unique_parent(whole);
	if (!class_is(driver, "IOBlockStorageDriver")) goto out;
	provider = unique_parent(driver);
	if (!class_is(provider, "IOAHCIBlockStorageDevice")) goto out;
	if (IORegistryEntryGetRegistryEntryID(provider, &n->extent.backing) != KERN_SUCCESS || !n->extent.backing ||
	    ioctl(fd, MEDIA_GETBASE, &base) < 0 || ioctl(fd, DKIOCGETBLOCKSIZE, &block) < 0 ||
	    ioctl(fd, DKIOCGETBLOCKCOUNT, &count) < 0 || !block || count > UINT64_MAX / block ||
	    count * block != (uint64_t)bytes || base > (uint64_t)(capacity - bytes) ||
	    (whole == media && (base != 0 || capacity != bytes))) goto out;
	n->extent.offset = base;
	n->extent.length = (uint64_t)bytes;
	n->rdev = st.st_rdev;
	n->leaf = bool_is(media, CFSTR("Leaf"), kCFBooleanTrue);
	ok = 1;
out:
	if (provider) IOObjectRelease(provider);
	if (driver) IOObjectRelease(driver);
	if (whole) IOObjectRelease(whole);
	if (scheme) IOObjectRelease(scheme);
	IOObjectRelease(media);
	return ok;
}

static int same_node(struct media_node a, struct media_node b)
{
	return a.id == b.id && a.scheme == b.scheme && a.whole == b.whole && a.leaf == b.leaf &&
	    a.rdev == b.rdev && a.extent.backing == b.extent.backing && a.extent.offset == b.extent.offset &&
	    a.extent.length == b.extent.length;
}

static int raw_media_name(io_registry_entry_t entry, char raw[NAME_LIMIT])
{
	CFTypeRef v = IORegistryEntryCreateCFProperty(entry, CFSTR("BSD Name"), NULL, 0);
	int ok;
	memcpy(raw, "/dev/r", 6);
	ok = v && CFGetTypeID(v) == CFStringGetTypeID() &&
	    CFStringGetCString(v, raw + 6, NAME_LIMIT - 6, kCFStringEncodingASCII);
	if (v) CFRelease(v);
	return ok && disk_name(raw, 1);
}

static int sibling_node(io_registry_entry_t entry, uint64_t id, struct media_node *node)
{
	char raw[NAME_LIMIT];
	int fd, ok;
	if (!raw_media_name(entry, raw)) return 0;
	fd = open(raw, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
	if (fd < 0) return 0;
	ok = extent(fd, raw, node) && node->id == id;
	close(fd);
	return ok;
}

static int slice_inventory(struct media_node target, const char *path, struct media_node *siblings, size_t *used)
{
	io_registry_entry_t media, scheme = IO_OBJECT_NULL, whole = IO_OBJECT_NULL, child;
	io_iterator_t it;
	int ok = 1, seen = 0;
	uint64_t id;
	const char *bsd = disk_name(path, 1);
	if (!bsd) bsd = disk_name(path, 0);
	*used = 0;
	if (!bsd || !(media = unique_media(bsd))) return 0;
	if (IORegistryEntryGetRegistryEntryID(media, &id) != KERN_SUCCESS || id != target.id) goto fail;
	/* The physical 10.9.5 probe found the scheme in the target's ancestry,
	 * but IORegistryEntryIDMatching did not match this unregistered service. */
	scheme = unique_parent(media);
	if (!class_is(scheme, "IOGUIDPartitionScheme") || IORegistryEntryGetRegistryEntryID(scheme, &id) != KERN_SUCCESS ||
	    id != target.scheme) goto fail;
	whole = unique_parent(scheme);
	if (!class_is(whole, "IOMedia") || IORegistryEntryGetRegistryEntryID(whole, &id) != KERN_SUCCESS || id != target.whole ||
	    IORegistryEntryGetChildIterator(whole, kIOServicePlane, &it) != KERN_SUCCESS) goto fail;
	while ((child = IOIteratorNext(it)) != IO_OBJECT_NULL) {
		if (IOObjectIsEqualTo(child, scheme)) seen++;
		else if (!class_is(child, "IOMediaBSDClient")) ok = 0;
		IOObjectRelease(child);
	}
	ok = ok && seen == 1 && IOIteratorIsValid(it);
	IOObjectRelease(it);
	if (!ok || IORegistryEntryGetChildIterator(scheme, kIOServicePlane, &it) != KERN_SUCCESS) goto fail;
	seen = 0;
	while ((child = IOIteratorNext(it)) != IO_OBJECT_NULL) {
		if (class_is(child, "IOMedia")) {
			if (IORegistryEntryGetRegistryEntryID(child, &id) != KERN_SUCCESS) ok = 0;
			else if (id == target.id) seen++;
			else if (*used == MOUNT_LIMIT || !sibling_node(child, id, &siblings[*used]) ||
			    siblings[*used].scheme != target.scheme || siblings[*used].whole != target.whole) ok = 0;
			else ++*used;
		} else if (!class_is(child, "IOMediaBSDClient")) ok = 0;
		IOObjectRelease(child);
	}
	ok = ok && seen == 1 && IOIteratorIsValid(it);
	IOObjectRelease(it);
	IOObjectRelease(whole);
	IOObjectRelease(scheme);
	IOObjectRelease(media);
	return ok;
fail:
	if (whole) IOObjectRelease(whole);
	if (scheme) IOObjectRelease(scheme);
	IOObjectRelease(media);
	return 0;
}

static enum media_overlap slice_layout(int fd, const char *path, const struct media_node *expected)
{
	struct media_node t, after, first[MOUNT_LIMIT], second[MOUNT_LIMIT];
	struct media_extent siblings[MOUNT_LIMIT];
	size_t i, n, m;
	enum media_overlap result;

	if (!path || !extent(fd, path, &t) || !t.scheme || !t.leaf ||
	    (expected && !same_node(*expected, t)) || !slice_inventory(t, path, first, &n)) return MEDIA_UNKNOWN;
	for (i = 0; i < n; i++) siblings[i] = first[i].extent;
	result = media_slice_overlaps_sibling(t.extent, siblings, n);
	if (result != MEDIA_DISJOINT) return result;
	if (!slice_inventory(t, path, second, &m) || n != m || !extent(fd, path, &after) || !same_node(t, after))
		return MEDIA_UNKNOWN;
	for (i = 0; i < n; i++) if (!same_node(first[i], second[i])) return MEDIA_UNKNOWN;
	return MEDIA_DISJOINT;
}

enum media_overlap media_darwin_slice_layout(int fd, const char *path)
{
	return slice_layout(fd, path, NULL);
}

static int unrelated_type(const char *type)
{
	return strcmp(type, "devfs") == 0 || strcmp(type, "autofs") == 0 || strcmp(type, "nfs") == 0;
}

static struct media_extent mount_extent(const struct statfs *row)
{
	char raw[NAME_LIMIT + 1];
	struct media_node m;
	struct media_extent unknown = {0, 0, 0};
	const char *bsd = disk_name(row->f_mntfromname, 0);
	int fd, ok;

	if (!bsd || strcmp(row->f_fstypename, "hfs") != 0) return unknown;
	snprintf(raw, sizeof(raw), "/dev/r%s", bsd);
	fd = open(raw, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
	if (fd < 0) return unknown;
	/* Native HFS in xnu-2422.115.4 stores the mounted device in FSID word 0.
	 * Check that binding, not merely the displayed mount source name. */
	ok = extent(fd, raw, &m) && m.rdev == (dev_t)row->f_fsid.val[0];
	close(fd);
	return ok ? m.extent : unknown;
}

static int complete_mounts(struct statfs *rows)
{
	int i, n = getfsstat(rows, sizeof(*rows) * MOUNT_LIMIT, MNT_NOWAIT);
	if (n <= 0 || n >= MOUNT_LIMIT) return 0;
	for (i = 0; i < n; i++) {
		if (!memchr(rows[i].f_fstypename, 0, sizeof(rows[i].f_fstypename)) ||
		    !memchr(rows[i].f_mntfromname, 0, sizeof(rows[i].f_mntfromname)) ||
		    !memchr(rows[i].f_mntonname, 0, sizeof(rows[i].f_mntonname))) return 0;
	}
	return n;
}

static int same_mounts(const struct statfs *a, const struct statfs *b, int n)
{
	int i;
	for (i = 0; i < n; i++) {
		if (memcmp(&a[i].f_fsid, &b[i].f_fsid, sizeof(a[i].f_fsid)) != 0 ||
		    strcmp(a[i].f_fstypename, b[i].f_fstypename) != 0 ||
		    strcmp(a[i].f_mntfromname, b[i].f_mntfromname) != 0 ||
		    strcmp(a[i].f_mntonname, b[i].f_mntonname) != 0) return 0;
	}
	return 1;
}

static enum media_overlap mount_overlap(int fd, const char *path, int check_external_journal)
{
	struct media_node t, after;
	struct media_extent mounts[MOUNT_LIMIT];
	struct statfs *rows;
	size_t used = 0;
	int i, n, unbound_journal = 0;
	enum media_overlap result = MEDIA_UNKNOWN;

	if (!path || !extent(fd, path, &t)) return MEDIA_UNKNOWN;
	rows = calloc(2 * MOUNT_LIMIT, sizeof(*rows));
	if (!rows) return MEDIA_UNKNOWN;
	n = complete_mounts(rows);
	if (!n) goto out;
	for (i = 0; i < n; i++) {
		if (strcmp(rows[i].f_fstypename, "hfs") == 0) {
			if (t.rdev == (dev_t)rows[i].f_fsid.val[0]) {
				result = MEDIA_OVERLAP;
				goto out;
			}
			/* The data-device FSID cannot rule out a separate live journal. */
			if (check_external_journal && (rows[i].f_flags & MNT_JOURNALED)) unbound_journal = 1;
		}
		if (!unrelated_type(rows[i].f_fstypename)) mounts[used++] = mount_extent(&rows[i]);
	}
	result = media_mount_overlap(t.extent, mounts, used);
	if (result == MEDIA_DISJOINT && unbound_journal) result = MEDIA_UNKNOWN;
	if (result == MEDIA_DISJOINT && (complete_mounts(rows + MOUNT_LIMIT) != n ||
	    !same_mounts(rows, rows + MOUNT_LIMIT, n) || !extent(fd, path, &after) ||
	    !same_node(t, after))) result = MEDIA_UNKNOWN;
out:
	free(rows);
	return result;
}

enum media_overlap media_darwin_mount_overlap(int fd, const char *path)
{
	return mount_overlap(fd, path, 1);
}

static int usable_gpt_slice(struct media_node t)
{
	io_service_t whole = IOServiceGetMatchingService(kIOMasterPortDefault, IORegistryEntryIDMatching(t.whole));
	struct media_node parent;
	char raw[NAME_LIMIT];
	void *buf = NULL;
	uint32_t block;
	uint64_t last;
	int fd = -1, ok = 0;

	if (!class_is(whole, "IOMedia") || !raw_media_name(whole, raw)) goto out;
	fd = open(raw, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
	if (fd < 0 || !extent(fd, raw, &parent) || parent.id != t.whole || parent.scheme ||
	    parent.extent.backing != t.extent.backing || ioctl(fd, DKIOCGETBLOCKSIZE, &block) < 0 ||
	    block < 512 || block > 4096 || (block & (block - 1)) || parent.extent.length > INT64_MAX ||
	    parent.extent.length % block || parent.extent.length < (uint64_t)block * 4 ||
	    posix_memalign(&buf, block, 2 * block) != 0) goto out;
	last = parent.extent.length - block;
	if (pread(fd, buf, block, block) == block && pread(fd, (char *)buf + block, block, (off_t)last) == block)
		ok = media_gpt_slice_usable(buf, (unsigned char *)buf + block, block,
		    parent.extent.length / block, t.extent.offset, t.extent.length);
out:
	free(buf);
	if (fd >= 0) close(fd);
	if (whole) IOObjectRelease(whole);
	return ok;
}

/* Candidate writer admission for the measured AHCI/GPT profile. The slice
 * lock excludes other opens of its minor, across aliases, and parent writes
 * (Mavericks run 50127992745). A live external HFS journal uses a writable
 * block open; an intersecting sibling is independently ruled out by layout.
 * This is not an exclusion of all future uses of the parent. */
int media_darwin_open_formatter(const char *path)
{
	struct media_node before, held;
	int fd;

	if (!path || (!disk_name(path, 0) && !disk_name(path, 1))) {
		errno = EINVAL;
		return -1;
	}
	fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
	if (fd < 0) return -1;
	if (!extent(fd, path, &before) || !before.leaf || !before.scheme) {
		close(fd);
		errno = ENOTSUP;
		return -1;
	}
	close(fd);
	fd = open(path, O_RDWR | O_EXLOCK | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0) return -1;
	if (!extent(fd, path, &held) || !same_node(before, held) ||
	    slice_layout(fd, path, &held) != MEDIA_DISJOINT || mount_overlap(fd, path, 0) != MEDIA_DISJOINT) goto busy;
	if (!usable_gpt_slice(held)) {
		close(fd);
		errno = ERANGE;
		return -1;
	}
	if (slice_layout(fd, path, &held) != MEDIA_DISJOINT) goto busy;
	return fd;
busy:
	close(fd);
	errno = EBUSY;
	return -1;
}

/* Resolve the held descriptor independently of the BSD name. The
 * 10.9.5 lock observation in run 50288384590 matched these registry IDs. */
static int unique_path(const char *path, io_registry_entry_t resolved)
{
    io_iterator_t iter;
    io_service_t media;
    int matches = 0, found = 0;
    if (IOServiceGetMatchingServices(kIOMasterPortDefault, IOServiceMatching("IOMedia"),
                                     &iter) != KERN_SUCCESS)
        return 0;
    while ((media = IOIteratorNext(iter))) {
        io_string_t candidate;
        if (IORegistryEntryInPlane(media, kIODeviceTreePlane)) {
            kern_return_t rc = IORegistryEntryGetPath(media, kIODeviceTreePlane, candidate);
            if (rc != KERN_SUCCESS) {
                fprintf(stderr, "device-tree path query failed kr=%d\n", rc);
                IOObjectRelease(media);
                IOObjectRelease(iter);
                return 0;
            }
            if (!strcmp(path, candidate)) {
                matches++;
                found |= IOObjectIsEqualTo(media, resolved);
            }
        }
        IOObjectRelease(media);
    }
    int valid = IOIteratorIsValid(iter);
    IOObjectRelease(iter);
    return valid && matches == 1 && found;
}

static int firmware_matches(int fd, uint64_t expected)
{
    dk_firmware_path_t fw;
    char path[sizeof fw.path + 20];
    uint64_t id;
    memset(&fw, 0, sizeof fw);
    if (ioctl(fd, DKIOCGETFIRMWAREPATH, &fw) ||
        !memchr(fw.path,0,sizeof fw.path) || fw.path[0]!='/' || !fw.path[1]) return 0;
    snprintf(path,sizeof path,"IODeviceTree:%s",fw.path);
    io_registry_entry_t entry = IORegistryEntryFromPath(kIOMasterPortDefault,path);
    if (!entry) return 0;
    int ok = IOObjectConformsTo(entry,"IOMedia") && unique_path(path,entry) &&
        IORegistryEntryGetRegistryEntryID(entry,&id)==KERN_SUCCESS && id && id==expected;
    IOObjectRelease(entry);
    return ok;
}

int media_darwin_bind(int fd, const char *path, struct media_binding *binding)
{
    struct media_node node;
    uint32_t logical, physical;
    int flags = fcntl(fd, F_GETFL);
    if (!path || !binding || !disk_name(path, 1) || flags < 0 ||
        (flags & (O_ACCMODE | O_APPEND)) != O_RDWR ||
        !extent(fd, path, &node) || !node.scheme || !node.leaf ||
        ioctl(fd, DKIOCGETBLOCKSIZE, &logical) || logical != 512 ||
        ioctl(fd, DKIOCGETPHYSICALBLOCKSIZE, &physical) || physical != 512 ||
        !firmware_matches(fd,node.id) ||
        slice_layout(fd, path, &node) != MEDIA_DISJOINT ||
        mount_overlap(fd, path, 0) != MEDIA_DISJOINT || !usable_gpt_slice(node)) return 0;
    *binding = (struct media_binding){node.extent,node.id,node.whole,node.scheme,node.rdev};
    return 1;
}

int media_darwin_recheck(int fd, const char *path, const struct media_binding *binding)
{
    struct media_binding now;
    return binding && media_darwin_bind(fd, path, &now) &&
        now.id == binding->id && now.whole == binding->whole &&
        now.scheme == binding->scheme && now.device == binding->device &&
        now.range.backing == binding->range.backing &&
        now.range.offset == binding->range.offset && now.range.length == binding->range.length;
}

int media_darwin_formatter_file(const char *path, int flags, mode_t mode)
{
	/* mke2fs measures geometry on a read descriptor before opening its write
	 * descriptor. Keep the first observed instance fixed for this process. */
	static struct media_node expected;
	struct media_node observed;
	struct stat st;
	int fd, error;

	if (!path) { errno = EINVAL; return -1; }
	if (disk_name(path, 0) || disk_name(path, 1)) {
		if (flags & (O_TRUNC | O_CREAT)) { errno = EINVAL; return -1; }
		if ((flags & O_ACCMODE) == O_RDONLY) fd = open(path, flags | O_NOFOLLOW, mode);
		else if ((flags & O_ACCMODE) == O_RDWR) fd = media_darwin_open_formatter(path);
		else { errno = EINVAL; return -1; }
		if (fd < 0) return -1;
		if (extent(fd, path, &observed) && (!expected.id || same_node(expected, observed))) {
			expected = observed;
			return fd;
		}
		close(fd);
		errno = EBUSY;
		return -1;
	}
	if ((flags & O_ACCMODE) == O_RDONLY) return open(path, flags, mode);
	if (lstat(path, &st) == 0 && !S_ISREG(st.st_mode)) { errno = ENOTSUP; return -1; }
	fd = open(path, (flags & ~O_TRUNC) | O_NOFOLLOW | O_NONBLOCK, mode);
	if (fd < 0) return -1;
	if (fstat(fd, &st) < 0) error = errno;
	else if (!S_ISREG(st.st_mode)) error = ENOTSUP;
	else if ((flags & O_TRUNC) && ftruncate(fd, 0) < 0) error = errno;
	else return fd;
	close(fd);
	errno = error;
	return -1;
}
