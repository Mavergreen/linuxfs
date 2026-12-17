/* Evidence only: O_RDONLY and read-only ioctl queries, never authorization. */
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>

/* Private queries from xnu-2422.115.4/bsd/sys/disk.h; verify on 10.9.5. */
#define SCOUT_GETBASE _IOR('d', 73, uint64_t)
#define SCOUT_ISVIRTUAL _IOR('d', 72, uint32_t)

static void geometry(const char *path, dev_t id, mode_t kind)
{
	struct stat st;
	uint64_t base, count;
	uint32_t logical, virtual;
	int fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
	if (fd < 0) { perror(path); return; }
	if (fstat(fd, &st) == 0 && id == st.st_rdev && kind == (st.st_mode & S_IFMT)) {
		if (ioctl(fd, SCOUT_GETBASE, &base) == 0) printf("  base=%llu\n", (unsigned long long)base);
		else perror("GETBASE");
		if (ioctl(fd, DKIOCGETBLOCKSIZE, &logical) == 0 && ioctl(fd, DKIOCGETBLOCKCOUNT, &count) == 0)
			printf("  blocksize=%u count=%llu\n", logical, (unsigned long long)count);
		else perror("geometry");
		if (ioctl(fd, SCOUT_ISVIRTUAL, &virtual) == 0) printf("  virtual=%u\n", virtual);
		else perror("ISVIRTUAL");
	} else puts("  fd identity mismatch");
	close(fd);
}

static void parents(io_registry_entry_t entry, unsigned depth)
{
	io_iterator_t it;
	io_registry_entry_t parent;
	io_name_t class;
	uint64_t id;

	if (depth == 16 || IOObjectGetClass(entry, class) != KERN_SUCCESS ||
	    IORegistryEntryGetRegistryEntryID(entry, &id) != KERN_SUCCESS) {
		puts("incomplete provider chain");
		return;
	}
	printf("%*s%s %llx\n", (int)depth, "", class, (unsigned long long)id);
	if (IOObjectConformsTo(entry, "IOMedia")) {
		const char *keys[] = {"BSD Name", "BSD Major", "BSD Minor", "Whole", "Leaf", "Base", "Size"};
		unsigned i;
		for (i = 0; i < sizeof(keys) / sizeof(*keys); i++) {
			CFStringRef key = CFStringCreateWithCString(NULL, keys[i], kCFStringEncodingUTF8);
			CFTypeRef property = IORegistryEntryCreateCFProperty(entry, key, NULL, 0);
			CFRelease(key);
			printf("%*s%s=", (int)depth + 1, "", keys[i]);
			if (property) {
				CFStringRef value = CFCopyDescription(property);
				char buf[128];
				puts(value && CFStringGetCString(value, buf, sizeof(buf), kCFStringEncodingUTF8) ? buf : "<unreadable>");
				if (value) CFRelease(value);
				CFRelease(property);
			} else puts("<absent>");
		}
	}
	if (IORegistryEntryGetParentIterator(entry, kIOServicePlane, &it) != KERN_SUCCESS)
		return;
	while ((parent = IOIteratorNext(it)) != IO_OBJECT_NULL) {
		parents(parent, depth + 1);
		IOObjectRelease(parent);
	}
	if (!IOIteratorIsValid(it)) puts("provider iterator invalidated");
	IOObjectRelease(it);
}

static void test_open(const char *path, int flags)
{
	int fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | flags);
	if (fd < 0) printf("read-only open %s lock=%d: %s\n", path, flags != 0, strerror(errno));
	else {
		printf("read-only open %s lock=%d: ok\n", path, flags != 0);
		close(fd);
	}
}

/* Caller establishes fresh fixed scratch identity. Never write the fd. */
static void try_writer(const char *path, int mode)
{
	int f = open(path, O_RDWR | O_NOFOLLOW | O_NONBLOCK | mode);
	if (f < 0) printf("writable open (no write) %s lock=%d: %s\n", path, mode != 0, strerror(errno));
	else {
		printf("writable open (no write) %s lock=%d: ok\n", path, mode != 0);
		close(f);
	}
}

static int lock_probe(const char *raw, const char *block, const char *parent, const char *peer)
{
	struct stat s, b;
	int fd, i;
	const char *paths[] = {raw, block};
	if (lstat(raw, &s) || lstat(block, &b) || !S_ISCHR(s.st_mode) || !S_ISBLK(b.st_mode) || s.st_rdev != b.st_rdev)
		return 2;
	for (i = 0; i < 2; i++) {
		fd = open(paths[i], O_RDWR | O_EXLOCK | O_NOFOLLOW | O_NONBLOCK);
		if (fd < 0) { perror(paths[i]); return 2; }
		if (fstat(fd, &s) || (s.st_mode & S_IFMT) != (i ? S_IFBLK : S_IFCHR) || s.st_rdev != b.st_rdev) { close(fd); return 2; }
		printf("holding %s writable O_EXLOCK (no write)\n", paths[i]);
		test_open(raw, 0);
		test_open(block, 0);
		test_open(parent, 0);
		try_writer(parent, 0);
		try_writer(peer, O_EXLOCK);
		close(fd);
	}
	puts("after close");
	fd = open(parent, O_RDWR | O_NOFOLLOW | O_NONBLOCK);
	if (fd < 0) { perror(parent); return 2; }
	printf("holding %s nonexclusive writable (no write)\n", parent);
	try_writer(raw, O_EXLOCK);
	try_writer(block, O_EXLOCK);
	close(fd);
	test_open(raw, 0);
	test_open(block, 0);
	return 0;
}

int main(int argc, char **argv)
{
	static struct statfs rows[256];
	if (argc == 6 && strcmp(argv[1], "--lock-slice") == 0)
		return lock_probe(argv[2], argv[3], argv[4], argv[5]);
	int i, n = getfsstat(rows, sizeof(rows), MNT_NOWAIT);
	if (n <= 0 || n >= (int)(sizeof(rows) / sizeof(*rows))) return 2;
	for (i = 0; i < n; i++)
		printf("mount type=%s from=%s on=%s flags=%x fsid=%x:%x\n",
		    rows[i].f_fstypename, rows[i].f_mntfromname, rows[i].f_mntonname,
		    rows[i].f_flags, rows[i].f_fsid.val[0], rows[i].f_fsid.val[1]);
	for (i = 1; i < argc; i++) {
		io_service_t m;
		struct stat st;
		char path[128];
		const char *a[] = {"/dev/", "/dev/r"};
		unsigned j;
		printf("=== %s ===\n", argv[i]);
		for (j = 0; j < sizeof(a) / sizeof(*a); j++) {
			snprintf(path, sizeof(path), "%s%s", a[j], argv[i]);
			if (lstat(path, &st) == 0) {
				printf("node %s %s %u:%u\n", path, S_ISBLK(st.st_mode) ? "block" : S_ISCHR(st.st_mode) ? "char" : "other",
				    major(st.st_rdev), minor(st.st_rdev));
				if (S_ISBLK(st.st_mode) || S_ISCHR(st.st_mode))
					geometry(path, st.st_rdev, st.st_mode & S_IFMT);
			} else perror(path);
		}
		m = IOServiceGetMatchingService(kIOMasterPortDefault, IOBSDNameMatching(kIOMasterPortDefault, 0, argv[i]));
		if (m == IO_OBJECT_NULL) { puts("no matched service"); continue; }
		parents(m, 0);
		IOObjectRelease(m);
	}
	return 0;
}
