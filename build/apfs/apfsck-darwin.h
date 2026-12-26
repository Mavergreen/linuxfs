/*
 * Included first in every apfsck source on Mavericks (apfsck.sh): 10.9 cannot mmap a disk, so apfsck's mmap, munmap and
 * pread go to apfsck-darwin.c, which reads into memory, in whole device blocks; its open is media_darwin_checker_file's
 * (never a mounted disk); its BLKGETSIZE64 ioctl is the disk's DKIOCGETBLOCKCOUNT times DKIOCGETBLOCKSIZE.
 * apfsck_darwin_not_checked (apfsck.patch) names a feature apfsck does not know, once, and leaves the result alone.
 */
#ifndef LINUXFS_APFSCK_DARWIN_H
#define LINUXFS_APFSCK_DARWIN_H

#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/types.h>
#include <unistd.h>

typedef long long loff_t;

void *apfsck_darwin_mmap(void *addr, size_t len, int prot, int flags, int fd, off_t off);
int apfsck_darwin_munmap(void *addr, size_t len);
ssize_t apfsck_darwin_pread(int fd, void *buf, size_t len, off_t off);
int apfsck_darwin_open(const char *path, int flags);
void apfsck_darwin_not_checked(const char *feature);
int apfsck_darwin_size(int fd, unsigned long long *bytes);

#define mmap apfsck_darwin_mmap
#define munmap apfsck_darwin_munmap
#define pread apfsck_darwin_pread
#define open apfsck_darwin_open
#define BLKGETSIZE64 0
#define ioctl(fd, request, arg) apfsck_darwin_size((fd), (arg))

#endif
