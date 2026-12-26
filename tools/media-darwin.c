#include "media-darwin.h"
#include "media-gpt.h"
#include "wipe.h"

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
#include <time.h>
#include <unistd.h>

/* xnu-2422.115.4/bsd/sys/disk.h, not exported by the 10.9 SDK.
 * evidence/media-overlap-physical.txt: base and size match gpt -r show. */
#define MEDIA_GETBASE _IOR('d', 73, uint64_t)

enum { MOUNT_LIMIT = 256, EXTENT_LIMIT = 512, NAME_LIMIT = 40 };
enum { STACK_LIMIT = 64, VISITED_LIMIT = 128 };
enum { EXLOCK_RETRIES = 15, EXLOCK_DELAY_NS = 100000000L };

struct media_node {
	struct media_extent extent;
	uint64_t id, scheme, whole;
	dev_t rdev;
	uint32_t logical_block;
	int leaf;
	int is_gpt;
	int is_whole;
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

static int scheme_class_supported(io_registry_entry_t entry, int *is_gpt)
{
	io_name_t actual;
	if (!entry || IOObjectGetClass(entry, actual) != KERN_SUCCESS || !media_is_supported_scheme(actual))
		return 0;
	if (is_gpt) *is_gpt = (strcmp(actual, "IOGUIDPartitionScheme") == 0);
	return 1;
}

static int is_virtual_stack_entry(io_registry_entry_t entry)
{
	io_name_t actual;
	return entry && IOObjectGetClass(entry, actual) == KERN_SUCCESS && media_is_virtual_stack_class(actual);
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

/* Accepts GPT, MBR, APM, or partitionless whole disks over any
 * IOBlockStorageDriver -> IOBlockStorageDevice transport (measured on
 * 10.9.5 for AHCI and disk images; USB/SCSI/etc. conform via
 * IOBlockStorageServices). */
static int extent(int fd, const char *path, struct media_node *n)
{
	struct stat st, node;
	const char *bsd;
	int raw, is_gpt = 0, is_whole = 0;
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
		is_whole = 1;
	} else if (bool_is(media, CFSTR("Whole"), kCFBooleanFalse)) {
		scheme = unique_parent(media);
		if (!scheme_class_supported(scheme, &is_gpt) ||
		    IORegistryEntryGetRegistryEntryID(scheme, &n->scheme) != KERN_SUCCESS || !n->scheme) goto out;
		whole = unique_parent(scheme);
		if (!class_is(whole, "IOMedia") || !bool_is(whole, CFSTR("Whole"), kCFBooleanTrue)) goto out;
	} else goto out;
	if (!number(whole, CFSTR("Size"), &capacity) || capacity < bytes ||
	    IORegistryEntryGetRegistryEntryID(whole, &n->whole) != KERN_SUCCESS) goto out;
	driver = unique_parent(whole);
	if (!class_is(driver, "IOBlockStorageDriver")) goto out;
	provider = unique_parent(driver);
	if (!provider || !IOObjectConformsTo(provider, "IOBlockStorageDevice")) goto out;
	if (IORegistryEntryGetRegistryEntryID(provider, &n->extent.backing) != KERN_SUCCESS || !n->extent.backing ||
	    ioctl(fd, MEDIA_GETBASE, &base) < 0 || ioctl(fd, DKIOCGETBLOCKSIZE, &block) < 0 ||
	    ioctl(fd, DKIOCGETBLOCKCOUNT, &count) < 0 || !block || count > UINT64_MAX / block ||
	    count * block != (uint64_t)bytes || base > (uint64_t)(capacity - bytes) ||
	    (whole == media && (base != 0 || capacity != bytes))) goto out;
	n->extent.offset = base;
	n->extent.length = (uint64_t)bytes;
	n->rdev = st.st_rdev;
	n->logical_block = block;
	n->leaf = bool_is(media, CFSTR("Leaf"), kCFBooleanTrue);
	n->is_gpt = is_gpt;
	n->is_whole = is_whole;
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
	    a.is_gpt == b.is_gpt && a.is_whole == b.is_whole &&
	    a.logical_block == b.logical_block && a.rdev == b.rdev &&
	    a.extent.backing == b.extent.backing && a.extent.offset == b.extent.offset &&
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

static int open_media_extent(io_registry_entry_t entry, struct media_node *node)
{
	char raw[NAME_LIMIT];
	int fd, ok;
	if (!raw_media_name(entry, raw)) return 0;
	fd = open(raw, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
	if (fd < 0) return 0;
	ok = extent(fd, raw, node);
	close(fd);
	return ok;
}

static int sibling_node(io_registry_entry_t entry, uint64_t id, struct media_node *node)
{
	return open_media_extent(entry, node) && node->id == id;
}

static int slice_inventory(struct media_node target, const char *path, struct media_node *siblings, size_t *used)
{
	io_registry_entry_t media, scheme = IO_OBJECT_NULL, whole = IO_OBJECT_NULL, child;
	io_iterator_t it;
	int ok = 1, seen = 0, is_gpt = 0;
	uint64_t id;
	const char *bsd = disk_name(path, 1);
	if (!bsd) bsd = disk_name(path, 0);
	*used = 0;
	if (!bsd || !(media = unique_media(bsd))) return 0;
	if (IORegistryEntryGetRegistryEntryID(media, &id) != KERN_SUCCESS || id != target.id) goto fail;
	if (!target.scheme) {
		if (!target.is_whole || !target.leaf ||
		    IORegistryEntryGetChildIterator(media, kIOServicePlane, &it) != KERN_SUCCESS) goto fail;
		while ((child = IOIteratorNext(it)) != IO_OBJECT_NULL) {
			if (!class_is(child, "IOMediaBSDClient")) ok = 0;
			IOObjectRelease(child);
		}
		ok = ok && IOIteratorIsValid(it);
		IOObjectRelease(it);
		IOObjectRelease(media);
		return ok;
	}
	/* The physical 10.9.5 probe found the scheme in the target's ancestry,
	 * but IORegistryEntryIDMatching did not match this unregistered service. */
	scheme = unique_parent(media);
	if (!scheme_class_supported(scheme, &is_gpt) || is_gpt != target.is_gpt ||
	    IORegistryEntryGetRegistryEntryID(scheme, &id) != KERN_SUCCESS ||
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

	if (!path || !extent(fd, path, &t) || !t.leaf ||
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

static int has_virtual_stack_parent(io_registry_entry_t entry)
{
	io_iterator_t it;
	io_registry_entry_t p;
	int found = 0;
	if (IORegistryEntryGetParentIterator(entry, kIOServicePlane, &it) != KERN_SUCCESS)
		return 0;
	while ((p = IOIteratorNext(it)) != IO_OBJECT_NULL) {
		if (is_virtual_stack_entry(p)) found = 1;
		IOObjectRelease(p);
	}
	if (!IOIteratorIsValid(it)) found = 0;
	IOObjectRelease(it);
	return found;
}

/* Walk CoreStorage/AppleRAID/AppleLVM parent chains to the underlying direct
 * physical IOMedia extents, stopping at each resolved backing IOMedia so
 * non-overlapping sibling slices on the same disk remain disjoint.
 * Live 10.9.5 CoreStorage and AppleRAID parent chains are UNVERIFIED
 * (static kext symbols only); unresolved chains fail closed. */
static int collect_virtual_backings(io_registry_entry_t start, struct media_extent *out,
    size_t cap, size_t *used)
{
	io_registry_entry_t stack[STACK_LIMIT];
	uint64_t visited[VISITED_LIMIT];
	size_t sp = 0, nvisited = 0, before_used = *used, i;
	uint64_t start_id, id;
	int ok = 1;

	if (IORegistryEntryGetRegistryEntryID(start, &start_id) != KERN_SUCCESS || !start_id ||
	    IOObjectRetain(start) != KERN_SUCCESS)
		return 0;
	visited[nvisited++] = start_id;
	stack[sp++] = start;

	while (ok && sp > 0) {
		io_registry_entry_t cur = stack[--sp];
		io_iterator_t it;
		io_registry_entry_t p;
		int saw_parent = 0;

		if (IORegistryEntryGetParentIterator(cur, kIOServicePlane, &it) != KERN_SUCCESS) {
			IOObjectRelease(cur);
			ok = 0;
			break;
		}
		while (ok && (p = IOIteratorNext(it)) != IO_OBJECT_NULL) {
			int seen = 0;
			saw_parent = 1;
			if (IORegistryEntryGetRegistryEntryID(p, &id) != KERN_SUCCESS || !id) {
				IOObjectRelease(p);
				ok = 0;
				break;
			}
			for (i = 0; i < nvisited; i++) {
				if (visited[i] == id) { seen = 1; break; }
			}
			if (seen) {
				IOObjectRelease(p);
				continue;
			}
			if (nvisited >= VISITED_LIMIT) {
				IOObjectRelease(p);
				ok = 0;
				break;
			}
			visited[nvisited++] = id;
			if (cur == start) {
				if (is_virtual_stack_entry(p)) {
					if (sp >= STACK_LIMIT) {
						IOObjectRelease(p);
						ok = 0;
						break;
					}
					stack[sp++] = p;
				} else if (scheme_class_supported(p, NULL)) {
					io_registry_entry_t whole = unique_parent(p);
					uint64_t whole_id = 0;
					int whole_seen = 0;
					IOObjectRelease(p);
					if (!class_is(whole, "IOMedia") ||
					    !bool_is(whole, CFSTR("Whole"), kCFBooleanTrue) ||
					    !has_virtual_stack_parent(whole) ||
					    IORegistryEntryGetRegistryEntryID(whole, &whole_id) != KERN_SUCCESS ||
					    !whole_id) {
						if (whole) IOObjectRelease(whole);
						ok = 0;
						break;
					}
					for (i = 0; i < nvisited; i++) {
						if (visited[i] == whole_id) { whole_seen = 1; break; }
					}
					if (whole_seen) {
						IOObjectRelease(whole);
						continue;
					}
					if (nvisited >= VISITED_LIMIT || sp >= STACK_LIMIT) {
						IOObjectRelease(whole);
						ok = 0;
						break;
					}
					visited[nvisited++] = whole_id;
					stack[sp++] = whole;
				} else {
					IOObjectRelease(p);
					ok = 0;
					break;
				}
			} else if (is_virtual_stack_entry(p)) {
				if (sp >= STACK_LIMIT) {
					IOObjectRelease(p);
					ok = 0;
					break;
				}
				stack[sp++] = p;
			} else if (class_is(p, "IOMedia")) {
				struct media_node m;
				int has_vstack = has_virtual_stack_parent(p);
				if (!has_vstack && open_media_extent(p, &m)) {
					if (*used >= cap) {
						IOObjectRelease(p);
						ok = 0;
						break;
					}
					out[(*used)++] = m.extent;
					IOObjectRelease(p);
				} else if (has_vstack && sp < STACK_LIMIT) {
					stack[sp++] = p;
				} else {
					IOObjectRelease(p);
					ok = 0;
					break;
				}
			} else if (class_is(p, "IOBlockStorageDriver") || sp >= STACK_LIMIT) {
				IOObjectRelease(p);
				ok = 0;
				break;
			} else {
				stack[sp++] = p;
			}
		}
		if (ok && (!saw_parent || !IOIteratorIsValid(it))) ok = 0;
		IOObjectRelease(it);
		IOObjectRelease(cur);
	}
	while (sp > 0) IOObjectRelease(stack[--sp]);
	return ok && *used > before_used;
}

static int resolve_mount_extents(const struct statfs *row, struct media_extent *out,
    size_t cap, size_t *used, dev_t *logical_rdev)
{
	char raw[NAME_LIMIT + 1];
	struct stat st, node;
	struct media_node m;
	io_registry_entry_t media;
	int64_t maj, min;
	const char *bsd = disk_name(row->f_mntfromname, 0);
	int fd, ok = 0;

	if (!bsd) return 0;
	snprintf(raw, sizeof(raw), "/dev/r%s", bsd);
	fd = open(raw, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
	if (fd < 0) return 0;
	if (fstat(fd, &st) < 0 || lstat(raw, &node) < 0 ||
	    (st.st_mode & S_IFMT) != (node.st_mode & S_IFMT) || st.st_rdev != node.st_rdev ||
	    !S_ISCHR(st.st_mode)) {
		close(fd);
		return 0;
	}
	/* Native HFS in xnu-2422.115.4 stores the mounted device in FSID word 0.
	 * Check that binding on the mounted node before resolving virtual layers. */
	if (strcmp(row->f_fstypename, "hfs") == 0 && st.st_rdev != (dev_t)row->f_fsid.val[0]) {
		close(fd);
		return 0;
	}
	if (logical_rdev) *logical_rdev = st.st_rdev;
	if (extent(fd, raw, &m)) {
		close(fd);
		if (*used >= cap) return 0;
		out[(*used)++] = m.extent;
		return 1;
	}
	close(fd);
	media = unique_media(bsd);
	if (!media) return 0;
	if (number(media, CFSTR("BSD Major"), &maj) && number(media, CFSTR("BSD Minor"), &min) &&
	    maj == major(st.st_rdev) && min == minor(st.st_rdev))
		ok = collect_virtual_backings(media, out, cap, used);
	IOObjectRelease(media);
	return ok;
}

static int root_extent(struct media_extent *out, size_t cap, size_t *used, dev_t *root_rdev)
{
	struct statfs root_fs;
	*used = 0;
	if (root_rdev) *root_rdev = 0;
	if (statfs("/", &root_fs) < 0 ||
	    !memchr(root_fs.f_fstypename, 0, sizeof(root_fs.f_fstypename)) ||
	    !memchr(root_fs.f_mntfromname, 0, sizeof(root_fs.f_mntfromname)))
		return 0;
	return resolve_mount_extents(&root_fs, out, cap, used, root_rdev);
}

static enum media_overlap root_overlap(struct media_node t, const char *path)
{
	struct media_extent roots[EXTENT_LIMIT];
	size_t used = 0;
	dev_t root_rdev = 0;
	(void)path;
	if (!root_extent(roots, EXTENT_LIMIT, &used, &root_rdev))
		return MEDIA_UNKNOWN;
	if (root_rdev && t.rdev == root_rdev)
		return MEDIA_OVERLAP;
	return media_mount_overlap(t.extent, roots, used);
}

static int unrelated_mount(const struct statfs *row)
{
	if (media_is_ignored_mount_type(row->f_fstypename))
		return 1;
	/* Protect every /dev/disk* mount regardless of f_fstypename (including
	 * third-party FUSE drivers that omit MNT_LOCAL). Skip !MNT_LOCAL and
	 * non-/dev/disk* virtual/FUSE mounts so they cannot poison the snapshot. */
	if (disk_name(row->f_mntfromname, 0) != NULL)
		return 0;
	return 1;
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
	struct media_extent mounts[EXTENT_LIMIT];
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
		if (!unrelated_mount(&rows[i])) {
			if (!resolve_mount_extents(&rows[i], mounts, EXTENT_LIMIT, &used, NULL)) {
				if (used >= EXTENT_LIMIT) {
					result = MEDIA_UNKNOWN;
					goto out;
				}
				mounts[used++] = (struct media_extent){0, 0, 0};
			}
		}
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
	    !media_valid_block_size(block) || parent.extent.length > INT64_MAX ||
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

static int read_physical_block(int fd, const char *path, uint32_t logical,
    uint32_t *out, int emit_stderr)
{
	uint32_t physical = 0;
	if (ioctl(fd, DKIOCGETPHYSICALBLOCKSIZE, &physical) < 0) {
		int err = errno;
		if (err == ENOTTY || err == ENOTSUP) {
			*out = logical;
			return 1;
		}
		if (emit_stderr)
			fprintf(stderr, "linuxfs formatter: refusing to erase %s: cannot query physical sector size: %s\n",
			    path, strerror(err));
		errno = err;
		return 0;
	}
	if (!media_valid_block_size(physical)) {
		if (emit_stderr)
			fprintf(stderr, "linuxfs formatter: refusing to erase %s: unsupported physical sector size %u\n",
			    path, physical);
		errno = ENOTSUP;
		return 0;
	}
	*out = physical;
	return 1;
}

/* Writer admission across supported IOBlockStorageDevice transports, GPT/MBR/APM
 * schemes, partitionless leaf whole disks, and 512..4096 power-of-2 sectors.
 * The slice lock excludes other opens of its minor, across aliases, and parent
 * writes (Mavericks run 50127992745). */
int media_darwin_open_formatter(const char *path)
{
	struct media_node before, held;
	enum media_overlap ov;
	uint32_t physical = 0;
	int fd, attempt, err;

	if (!path || (!disk_name(path, 0) && !disk_name(path, 1))) {
		fprintf(stderr, "linuxfs formatter: invalid device path\n");
		errno = EINVAL;
		return -1;
	}
	fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
	if (fd < 0) {
		err = errno;
		fprintf(stderr, "linuxfs formatter: cannot open %s: %s\n", path, strerror(err));
		errno = err;
		return -1;
	}
	if (!extent(fd, path, &before)) {
		fprintf(stderr, "linuxfs formatter: unsupported or unresolved device %s\n", path);
		close(fd);
		errno = ENOTSUP;
		return -1;
	}
	ov = root_overlap(before, path);
	if (ov != MEDIA_DISJOINT) {
		fprintf(stderr, "linuxfs formatter: refusing to erase %s: %s\n", path,
		    ov == MEDIA_OVERLAP ? "overlaps startup volume" : "cannot verify startup volume");
		close(fd);
		errno = EBUSY;
		return -1;
	}
	if (!before.leaf) {
		fprintf(stderr, "linuxfs formatter: refusing to erase %s: %s\n", path,
		    before.is_whole ? "whole disk has partitions" : "device is not a leaf volume");
		close(fd);
		errno = ENOTSUP;
		return -1;
	}
	if (!media_valid_block_size(before.logical_block)) {
		fprintf(stderr, "linuxfs formatter: refusing to erase %s: unsupported sector size %u\n",
		    path, before.logical_block);
		close(fd);
		errno = ENOTSUP;
		return -1;
	}
	if (!read_physical_block(fd, path, before.logical_block, &physical, 1)) {
		err = errno;
		close(fd);
		errno = err;
		return -1;
	}
	ov = mount_overlap(fd, path, 0);
	if (ov != MEDIA_DISJOINT) {
		fprintf(stderr, "linuxfs formatter: refusing to erase %s: %s\n", path,
		    ov == MEDIA_OVERLAP ? "device or backing extent is mounted" : "cannot verify mounted volumes");
		close(fd);
		errno = EBUSY;
		return -1;
	}
	close(fd);
	for (attempt = 0; ; attempt++) {
		fd = open(path, O_RDWR | O_EXLOCK | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
		if (fd >= 0) break;
		err = errno;
		if (err != EAGAIN && err != EWOULDBLOCK && err != EBUSY) {
			fprintf(stderr, "linuxfs formatter: cannot open %s for exclusive write: %s\n",
			    path, strerror(err));
			errno = err;
			return -1;
		}
		if (attempt >= EXLOCK_RETRIES) {
			fprintf(stderr, "linuxfs formatter: refusing to erase %s: device is busy after retrying exclusive lock\n",
			    path);
			errno = EBUSY;
			return -1;
		}
		{
			struct timespec ts = { 0, EXLOCK_DELAY_NS };
			while (nanosleep(&ts, &ts) < 0 && errno == EINTR) {}
		}
	}
	if (!extent(fd, path, &held) || !same_node(before, held)) {
		fprintf(stderr, "linuxfs formatter: refusing to erase %s: device changed during open\n", path);
		goto busy;
	}
	ov = root_overlap(held, path);
	if (ov != MEDIA_DISJOINT) {
		fprintf(stderr, "linuxfs formatter: refusing to erase %s: %s\n", path,
		    ov == MEDIA_OVERLAP ? "overlaps startup volume" : "cannot verify startup volume");
		goto busy;
	}
	if (slice_layout(fd, path, &held) != MEDIA_DISJOINT) {
		fprintf(stderr, "linuxfs formatter: refusing to erase %s: partition overlaps a sibling or layout is unreadable\n",
		    path);
		goto busy;
	}
	ov = mount_overlap(fd, path, 0);
	if (ov != MEDIA_DISJOINT) {
		fprintf(stderr, "linuxfs formatter: refusing to erase %s: %s\n", path,
		    ov == MEDIA_OVERLAP ? "device or backing extent is mounted" : "cannot verify mounted volumes");
		goto busy;
	}
	if (held.is_gpt && !usable_gpt_slice(held)) {
		fprintf(stderr, "linuxfs formatter: refusing to erase %s: GPT slice overlaps partition table metadata\n", path);
		close(fd);
		errno = ERANGE;
		return -1;
	}
	if (slice_layout(fd, path, &held) != MEDIA_DISJOINT) {
		fprintf(stderr, "linuxfs formatter: refusing to erase %s: partition layout changed during admission\n", path);
		goto busy;
	}
	return fd;
busy:
	close(fd);
	errno = EBUSY;
	return -1;
}

int media_darwin_bind(int fd, const char *path, struct media_binding *binding)
{
    struct media_node node;
    uint32_t logical, physical;
    int flags = fcntl(fd, F_GETFL);
    if (!path || !binding || (!disk_name(path, 0) && !disk_name(path, 1)) || flags < 0 ||
        (flags & (O_ACCMODE | O_APPEND)) != O_RDWR ||
        !extent(fd, path, &node) || !node.leaf ||
        root_overlap(node, path) != MEDIA_DISJOINT ||
        ioctl(fd, DKIOCGETBLOCKSIZE, &logical) || !media_valid_block_size(logical) ||
        logical != node.logical_block ||
        !read_physical_block(fd, path, logical, &physical, 1) ||
        slice_layout(fd, path, &node) != MEDIA_DISJOINT ||
        mount_overlap(fd, path, 0) != MEDIA_DISJOINT ||
        (node.is_gpt && !usable_gpt_slice(node))) return 0;
    *binding = (struct media_binding){
        node.extent, node.id, node.whole, node.scheme, node.rdev,
        logical, physical, node.is_gpt
    };
    return 1;
}

int media_darwin_recheck(int fd, const char *path, const struct media_binding *binding)
{
    struct media_binding now;
    return binding && media_darwin_bind(fd, path, &now) &&
        now.id == binding->id && now.whole == binding->whole &&
        now.scheme == binding->scheme && now.device == binding->device &&
        now.logical_block == binding->logical_block &&
        now.physical_block == binding->physical_block &&
        now.is_gpt == binding->is_gpt &&
        now.range.backing == binding->range.backing &&
        now.range.offset == binding->range.offset && now.range.length == binding->range.length;
}

struct formatter_wipe {
	int fd;
	const char *path;
	struct media_binding binding;
};

static int formatter_wipe_check(void *context)
{
	struct formatter_wipe *w = context;
	return media_darwin_recheck(w->fd, w->path, &w->binding);
}

static ssize_t formatter_wipe_write(void *context, const void *buf, size_t n, off_t pos)
{
	return pwrite(((struct formatter_wipe *)context)->fd, buf, n, pos);
}

static int formatter_wipe_flush(void *context)
{
	return fsync(((struct formatter_wipe *)context)->fd);
}

/* mkntfs -Q and mkfs.f2fs leave a Btrfs primary superblock at 64 KiB, which
 * the probe tries before NTFS and F2FS: Mavericks run 50494595041 remounted the
 * old Btrfs volume after both reformats. Clear the same ranges the Btrfs and
 * APFS writers clear, through the admitted descriptor, before any write. */
static int formatter_wipe(int fd, const char *path)
{
	struct formatter_wipe w;
	struct wipe_io io;

	memset(&w, 0, sizeof(w));
	w.fd = fd;
	w.path = path;
	if (!media_darwin_bind(fd, path, &w.binding)) return -1;
	io.context = &w;
	io.length = w.binding.range.length;
	io.block_size = w.binding.physical_block > w.binding.logical_block
	    ? w.binding.physical_block : w.binding.logical_block;
	io.check = formatter_wipe_check;
	io.write = formatter_wipe_write;
	io.flush = formatter_wipe_flush;
	return media_wipe_signatures(&io);
}

int media_darwin_formatter_file(const char *path, int flags, mode_t mode)
{
	/* mke2fs measures geometry on a read descriptor before opening its write
	 * descriptor. Keep the first observed instance fixed for this process. */
	static struct media_node expected;
	/* Wipe once, on the first admitted writer: a later writer open in the
	 * same process may follow the formatter's own writes. */
	static int wiped;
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
		if (!extent(fd, path, &observed)) {
			if ((flags & O_ACCMODE) == O_RDONLY) {
				fprintf(stderr, "linuxfs formatter: unsupported or unresolved device %s\n", path);
				close(fd);
				errno = ENOTSUP;
			} else {
				fprintf(stderr, "linuxfs formatter: refusing to erase %s: cannot verify device identity\n", path);
				close(fd);
				errno = EBUSY;
			}
			return -1;
		}
		if (expected.id && !same_node(expected, observed)) {
			fprintf(stderr, "linuxfs formatter: refusing to erase %s: device identity changed between opens\n", path);
			close(fd);
			errno = EBUSY;
			return -1;
		}
		expected = observed;
		if ((flags & O_ACCMODE) == O_RDWR && !wiped) {
			if (formatter_wipe(fd, path)) {
				fprintf(stderr, "linuxfs formatter: refusing to erase %s: cannot clear stale filesystem signatures\n", path);
				close(fd);
				errno = EIO;
				return -1;
			}
			wiped = 1;
		}
		return fd;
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

/* platform: MEASURED on 10.9.5, a disk gone after 5 of 60 writes: on the block node the other 55 and fsync succeeded, and only
 *           DKIOCSYNCHRONIZECACHE failed (ENXIO). A regular file answers it ENOTTY. Which errors a real disk without the command
 *           gives is UNVERIFIED */
int media_darwin_flush(int fd)
{
	struct stat st;
	int err;

	if (fsync(fd) != 0) return -1;
	if (ioctl(fd, DKIOCSYNCHRONIZECACHE, NULL) == 0) return 0;
	err = errno;
	if (err == ENOTTY) return 0;
	if ((err == ENOTSUP || err == EOPNOTSUPP) && fstat(fd, &st) == 0 && !S_ISREG(st.st_mode)) return 0;
	errno = err;
	return -1;
}

/* The first instance a checker opened: every later open in the process must be the same one */
static struct media_node checker_expected;

/* Why the disk FD (PATH, resolved as N) may not be checked, its errno in *err; NULL when it may */
static const char *checker_disk_refused(int fd, const char *path, const struct media_node *n, int *err)
{
	enum media_overlap ov;
	uint32_t physical;

	*err = EBUSY;
	if (checker_expected.id && !same_node(checker_expected, *n)) return "device changed between opens";
	ov = root_overlap(*n, path);
	if (ov != MEDIA_DISJOINT) return ov == MEDIA_OVERLAP ? "overlaps startup volume" : "cannot verify startup volume";
	*err = ENOTSUP;
	if (!n->leaf) return n->is_whole ? "whole disk has partitions" : "device is not a leaf volume";
	if (!media_valid_block_size(n->logical_block) || !read_physical_block(fd, path, n->logical_block, &physical, 0))
		return "unsupported sector size";
	*err = EBUSY;
	if (slice_layout(fd, path, n) != MEDIA_DISJOINT) return "partition overlaps a sibling or layout is unreadable";
	ov = mount_overlap(fd, path, 0);
	if (ov != MEDIA_DISJOINT)
		return ov == MEDIA_OVERLAP ? "device or backing extent is mounted" : "cannot verify mounted volumes";
	if (n->is_gpt && !usable_gpt_slice(*n)) {
		*err = ERANGE;
		return "GPT slice overlaps partition table metadata";
	}
	if (slice_layout(fd, path, n) != MEDIA_DISJOINT) return "partition layout changed during admission";
	return NULL;
}

static int checker_refuse(int fd, const char *path, const char *why, int err)
{
	fprintf(stderr, "linuxfs checker: refusing %s: %s\n", path, why);
	if (fd >= 0) close(fd);
	errno = err;
	return -1;
}

static int checker_open(const char *path, int flags)
{
	int fd = open(path, flags | O_NOFOLLOW), err = errno;

	if (fd >= 0) return fd;
	if (err == EAGAIN || err == EWOULDBLOCK) {
		fprintf(stderr, "linuxfs checker: refusing %s: a linuxfs formatter or checker has it\n", path);
		err = EBUSY;
	} else
		fprintf(stderr, "linuxfs checker: cannot open %s: %s\n", path, strerror(err));
	errno = err;
	return -1;
}

int media_darwin_checker_file(const char *path, int flags, mode_t mode)
{
	const char *only = getenv(MEDIA_CHECKER_DEVICE), *why;
	struct media_node before, held;
	struct stat st;
	int fd, err, disk, acc = flags & O_ACCMODE;

	(void)mode;
	if (!path || (flags & (O_TRUNC | O_CREAT)) || (acc != O_RDONLY && acc != O_RDWR)) { errno = EINVAL; return -1; }
	disk = disk_name(path, 0) || disk_name(path, 1);
	if (!only || strcmp(path, only) != 0) return checker_refuse(-1, path, "it is not the device being checked", EPERM);
	if (!disk && geteuid() == 0) return checker_refuse(-1, path, "it is not a disk", EPERM);
	flags &= ~(O_SHLOCK | O_EXLOCK | O_EXCL | O_NONBLOCK);
	if (!disk) {
		if ((fd = checker_open(path, flags)) < 0) return -1;
		if (fstat(fd, &st) < 0 || !S_ISREG(st.st_mode)) return checker_refuse(fd, path, "it is not a regular file", ENOTSUP);
		return fd;
	}
	/* platform: judged through a read-only descriptor before any read-write open, as the formatter does: on 10.9.5 a partitioned whole
	 * disk judged after its read-write open was admitted (CI run 51843749903, Erase job 160287880913, case 85) */
	if ((fd = checker_open(path, (flags & ~O_ACCMODE) | O_RDONLY)) < 0) return -1;
	if (!extent(fd, path, &before)) return checker_refuse(fd, path, "unsupported or unresolved device", ENOTSUP);
	if ((why = checker_disk_refused(fd, path, &before, &err))) return checker_refuse(fd, path, why, err);
	if (acc == O_RDWR) {
		close(fd);
		/* platform: 10.9 refuses fcntl(F_SETFL) clearing O_NONBLOCK on /dev/rdisk (CI run 51776233394, job 160072109352: "cannot
		 * clear O_NONBLOCK"), so a writer keeps it, as the formatter's does; a reader takes no lock and so needs none */
		if ((fd = checker_open(path, flags | O_EXLOCK | O_NONBLOCK)) < 0) return -1;
		if (!extent(fd, path, &held) || !same_node(before, held))
			return checker_refuse(fd, path, "device changed during open", EBUSY);
		if ((why = checker_disk_refused(fd, path, &held, &err))) return checker_refuse(fd, path, why, err);
	}
	checker_expected = before;
	return fd;
}
