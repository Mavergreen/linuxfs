#include <sys/types.h>
int scout_dup(int);
int scout_fsync(int);
ssize_t scout_pread(int, void *, size_t, off_t);
ssize_t scout_pwrite(int, const void *, size_t, off_t);
#ifdef SCOUT_REDIRECT
#define pread scout_pread
#define pwrite scout_pwrite
#define fsync scout_fsync
#endif
