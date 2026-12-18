CFLAGS = -O2 -std=gnu11 -include include/config.h -DBTRFS_FLAT_INCLUDES -D_XOPEN_SOURCE=700 -fno-strict-aliasing -fPIC -I. -I./include -DCRYPTOPROVIDER_BUILTIN=1 -DCOMPRESSION_LZO=0 -DCOMPRESSION_ZSTD=0
crypto/blake2b-sse2.o: CFLAGS += -msse2
crypto/blake2b-sse41.o: CFLAGS += -msse4.1
crypto/blake2b-avx2.o: CFLAGS += -mavx2
crypto/sha256-x86.o: CFLAGS += -msse4.1 -msha
