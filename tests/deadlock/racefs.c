/* racefs -- a FUSE filesystem of its own, with nothing of linuxfs in it: a folder of this Mac's own disk, passed through.
 * libfuse 2's API, which Mavergreen's macFUSE and upstream's 4.0.5 both have. usage: racefs BACKING MOUNTPOINT [fuse options] */
#define FUSE_USE_VERSION 26
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <fuse.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/time.h>
#include <unistd.h>

static char root[PATH_MAX];
#define P(b, p) char b[PATH_MAX]; snprintf(b, sizeof b, "%s%s", root, p)
#define R(e) return (e) < 0 ? -errno : 0

static int r_getattr(const char *p, struct stat *s) { P(a, p); R(lstat(a, s)); }
static int r_mknod(const char *p, mode_t m, dev_t d) { int f; P(a, p); (void)d; f = open(a, O_CREAT | O_EXCL | O_WRONLY, m); if (f < 0) return -errno; close(f); return 0; }
static int r_mkdir(const char *p, mode_t m) { P(a, p); R(mkdir(a, m)); }
static int r_unlink(const char *p) { P(a, p); R(unlink(a)); }
static int r_rmdir(const char *p) { P(a, p); R(rmdir(a)); }
static int r_rename(const char *p, const char *q) { P(a, p); P(b, q); R(rename(a, b)); }
static int r_link(const char *p, const char *q) { P(a, p); P(b, q); R(link(a, b)); }
static int r_chmod(const char *p, mode_t m) { P(a, p); R(chmod(a, m)); }
static int r_chown(const char *p, uid_t u, gid_t g) { P(a, p); R(lchown(a, u, g)); }
static int r_truncate(const char *p, off_t n) { P(a, p); R(truncate(a, n)); }
static int r_utimens(const char *p, const struct timespec t[2]) {
	struct timeval v[2] = { { t[0].tv_sec, (int)(t[0].tv_nsec / 1000) }, { t[1].tv_sec, (int)(t[1].tv_nsec / 1000) } };
	P(a, p); R(utimes(a, v));
}
static int r_open(const char *p, struct fuse_file_info *i) { int f; P(a, p); f = open(a, i->flags & (O_ACCMODE | O_APPEND)); if (f < 0) return -errno; i->fh = (uint64_t)f; return 0; }
static int r_release(const char *p, struct fuse_file_info *i) { (void)p; close((int)i->fh); return 0; }
static int r_read(const char *p, char *b, size_t n, off_t o, struct fuse_file_info *i) { ssize_t r = pread((int)i->fh, b, n, o); (void)p; return r < 0 ? -errno : (int)r; }
static int r_write(const char *p, const char *b, size_t n, off_t o, struct fuse_file_info *i) { ssize_t r = pwrite((int)i->fh, b, n, o); (void)p; return r < 0 ? -errno : (int)r; }
static int r_statfs(const char *p, struct statvfs *s) { P(a, p); R(statvfs(a, s)); }
static int r_readdir(const char *p, void *buf, fuse_fill_dir_t fill, off_t o, struct fuse_file_info *i) {
	struct dirent *e; DIR *d; P(a, p); (void)o; (void)i;
	d = opendir(a); if (!d) return -errno;
	while ((e = readdir(d))) fill(buf, e->d_name, NULL, 0);
	closedir(d); return 0;
}
static struct fuse_operations ops = {
	.getattr = r_getattr, .mknod = r_mknod, .mkdir = r_mkdir, .unlink = r_unlink, .rmdir = r_rmdir, .rename = r_rename, .link = r_link,
	.chmod = r_chmod, .chown = r_chown, .truncate = r_truncate, .utimens = r_utimens, .open = r_open, .release = r_release,
	.read = r_read, .write = r_write, .statfs = r_statfs, .readdir = r_readdir,
};
int main(int c, char **v) {
	if (c < 3 || !realpath(v[1], root)) { fprintf(stderr, "usage: racefs BACKING MOUNTPOINT [fuse options]\n"); return 2; }
	v[1] = v[0];
	return fuse_main(c - 1, v + 1, &ops, NULL);
}
