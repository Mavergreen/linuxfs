/* Btrfs userspace integer and endian ABI on Mavericks. */
#ifndef LINUXFS_BTRFS_DARWIN_ABI_H
#define LINUXFS_BTRFS_DARWIN_ABI_H

#include <stdint.h>
#include <errno.h>

/* keep corruption distinct from ordinary I/O errors. */
#ifndef EUCLEAN
#define EUCLEAN EFTYPE
#endif

/* Match Linux UAPI's x86-64 LL64 types, including printf compatibility. */
typedef unsigned char __u8;
typedef unsigned short __u16;
typedef unsigned int __u32;
typedef unsigned long long __u64;
typedef signed char __s8;
typedef signed short __s16;
typedef signed int __s32;
typedef signed long long __s64;

#ifndef __BYTE_ORDER
#define __BYTE_ORDER __BYTE_ORDER__
#endif
#ifndef __LITTLE_ENDIAN
#define __LITTLE_ENDIAN __ORDER_LITTLE_ENDIAN__
#endif
#ifndef __BIG_ENDIAN
#define __BIG_ENDIAN __ORDER_BIG_ENDIAN__
#endif
#define bswap_16(value) __builtin_bswap16(value)
#define bswap_32(value) __builtin_bswap32(value)
#define bswap_64(value) __builtin_bswap64(value)

#endif
