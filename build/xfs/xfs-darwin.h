/*
 * Included first in every xfsprogs source on Mavericks (mkfs.sh), in place of the Linux, liburcu, inih and libblkid headers
 * it leaves empty. Every read, write and flush upstream makes goes to xfs-darwin.c, which ends the program with status 1 when
 * one fails; no ioctl of upstream's reaches the disk.
 */
#ifndef LINUXFS_XFS_DARWIN_H
#define LINUXFS_XFS_DARWIN_H

#include <sys/types.h>
#include <sys/param.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/ucred.h>
#include <sys/xattr.h>
#include <errno.h>
#include <fcntl.h>
#include <getopt.h>
#include <libkern/OSByteOrder.h>
#include <machine/endian.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>
#include <uuid/uuid.h>

/* include/xfs_arch.h takes the big-endian branch when these are undefined */
#define __LITTLE_ENDIAN 1234
#define __BIG_ENDIAN 4321
#define __BYTE_ORDER __LITTLE_ENDIAN

/* include/xfs.h knows no other platform */
#define __linux__ 1

/* include/bitops.h and libxfs/init.c have their own */
#define fls xfs_fls
#undef PAGE_SHIFT
#undef PAGE_SIZE
#undef cr_gid

typedef uint8_t __u8;
typedef uint16_t __u16;
typedef uint32_t __u32;
typedef uint64_t __u64;
typedef int8_t __s8;
typedef int16_t __s16;
typedef int32_t __s32;
typedef int64_t __s64;
typedef long __kernel_long_t;
typedef int __kernel_rwf_t;
#define __bitwise
typedef int64_t loff_t;
typedef off_t off64_t;

#undef ENOATTR
#define EUCLEAN 117
#define O_DIRECT 0
#define XFS_SUPER_MAGIC 0x58465342
#define FALLOC_FL_ZERO_RANGE 0x10

#define BLKGETSIZE64 1
#define BLKDISCARD 2
#define BLKROTATIONAL 3
#define BLKGETZONESZ 4
#define BLKREPORTZONE 5
#define BLKREPORTZONEV2 6
#define BLKRESETZONE 7
#define BLKFINISHZONE 8
struct blk_zone {
	__u64 start, len, wp;
	__u8 type, cond, non_seq, reset, resv[4];
	__u64 capacity;
	__u8 reserved[24];
};
struct blk_zone_report {
	__u64 sector;
	__u32 nr_zones, flags;
	struct blk_zone zones[];
};
struct blk_zone_range {
	__u64 sector, nr_sectors;
};
enum { BLK_ZONE_TYPE_CONVENTIONAL = 1, BLK_ZONE_TYPE_SEQWRITE_REQ, BLK_ZONE_TYPE_SEQWRITE_PREF };
enum { BLK_ZONE_COND_NOT_WP, BLK_ZONE_COND_EMPTY, BLK_ZONE_COND_IMP_OPEN, BLK_ZONE_COND_EXP_OPEN, BLK_ZONE_COND_CLOSED,
       BLK_ZONE_COND_READONLY = 0xd, BLK_ZONE_COND_FULL, BLK_ZONE_COND_OFFLINE };

/* One thread: liburcu's read locks are nothing, its atomics the compiler's */
#define rcu_init() ((void)0)
#define rcu_register_thread() ((void)0)
#define rcu_unregister_thread() ((void)0)
#define rcu_read_lock() ((void)0)
#define rcu_read_unlock() ((void)0)
#define cmm_smp_mb() __sync_synchronize()
#define uatomic_read(p) __atomic_load_n(p, __ATOMIC_SEQ_CST)
#define uatomic_set(p, v) __atomic_store_n(p, v, __ATOMIC_SEQ_CST)
#define uatomic_add(p, v) ((void)__atomic_add_fetch(p, v, __ATOMIC_SEQ_CST))
#define uatomic_sub(p, v) ((void)__atomic_sub_fetch(p, v, __ATOMIC_SEQ_CST))
#define uatomic_inc(p) uatomic_add(p, 1)
#define uatomic_dec(p) uatomic_sub(p, 1)
#define uatomic_add_return(p, v) __atomic_add_fetch(p, v, __ATOMIC_SEQ_CST)
#define uatomic_sub_return(p, v) __atomic_sub_fetch(p, v, __ATOMIC_SEQ_CST)
#define uatomic_cmpxchg(p, o, n) __sync_val_compare_and_swap(p, o, n)
#define HAVE_LIBURCU_ATOMIC64 1

/* No config file is read (-c is refused), and no mount table: the media guard has that check */
struct mntent {
	char *mnt_fsname, *mnt_dir, *mnt_type;
};
#define setmntent(path, mode) ((void)(path), (FILE *)NULL)
#define getmntent(f) ((void)(f), (struct mntent *)NULL)
#define endmntent(f) ((void)(f))
#define ini_parse(path, handler, user) ((void)(handler), -1)

/* mkfs/proto.c copies files in only for -p, which the wrapper never passes */
#define SEEK_HOLE 3
#define SEEK_DATA 4
#define st_atim st_atimespec
#define st_mtim st_mtimespec
#define O_NOATIME 0
#define O_PATH 0
#define XATTR_LIST_MAX 65536
#define XATTR_TRUSTED_PREFIX "trusted."
#define XATTR_TRUSTED_PREFIX_LEN (sizeof(XATTR_TRUSTED_PREFIX) - 1)
#define XATTR_SECURITY_PREFIX "security."
#define XATTR_SECURITY_PREFIX_LEN (sizeof(XATTR_SECURITY_PREFIX) - 1)
#define XATTR_USER_PREFIX "user."
#define XATTR_USER_PREFIX_LEN (sizeof(XATTR_USER_PREFIX) - 1)
#define fgetxattr(fd, name, buf, len) (errno = ENOTSUP, -1)
#define lgetxattr(path, name, buf, len) (errno = ENOTSUP, -1)
#define flistxattr(fd, buf, len) (errno = ENOTSUP, -1)
#define llistxattr(path, buf, len) (errno = ENOTSUP, -1)

#define memalign xfs_darwin_memalign
#define reallocarray xfs_darwin_reallocarray
#define fallocate(fd, mode, off, len) (errno = ENOTSUP, -1)
#define getrandom(buf, len, flags) (arc4random_buf(buf, len), (ssize_t)(len))

void *xfs_darwin_memalign(size_t align, size_t len);
void *xfs_darwin_reallocarray(void *p, size_t n, size_t size);

/* Whether MODE is a disk's: upstream takes a block device only */
#define XFS_DARWIN_ISDISK(mode) (S_ISBLK(mode) || S_ISCHR(mode))

int xfs_darwin_open(const char *path, int flags, mode_t mode);
void xfs_darwin_topology(const char *path, int *logical, int *physical);
ssize_t xfs_darwin_pread(int fd, void *buf, size_t len, off_t off);
ssize_t xfs_darwin_pwrite(int fd, const void *buf, size_t len, off_t off);
ssize_t xfs_darwin_write(int fd, const void *buf, size_t len);
int xfs_darwin_fsync(int fd);

#ifndef LINUXFS_XFS_DARWIN_C
#define pread xfs_darwin_pread
#define pwrite xfs_darwin_pwrite
#define write(fd, buf, len) xfs_darwin_write(fd, buf, len)
#define fsync xfs_darwin_fsync
#undef ioctl
#define ioctl(fd, request, arg) ((void)(fd), (void)(arg), errno = ENOTTY, -1)
#endif

#endif
