/* Export the ordered operations to a pipe for independent Linux checks. */
#include "format.h"
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <sys/stat.h>
#include <string.h>

static int output(void *context, off_t offset, const void *data, size_t size)
{
    FILE *stream = context;
    return fprintf(stream,"%lld %zu\n",(long long)offset,size)<0 ||
        (size && fwrite(data,1,size,stream)!=size);
}

int main(int argc, char **argv)
{
    struct stat st;
    if (argc!=3 || !*argv[1] || strlen(argv[1])>12 ||
        strspn(argv[1],"0123456789")!=strlen(argv[1]) ||
        fstat(1,&st) || !S_ISFIFO(st.st_mode)) return 2;
    if (btrfs_build(strtoull(argv[1],NULL,10),argv[2])) return 3;
    if (btrfs_emit(output,stdout) || fflush(stdout) || ferror(stdout)) return 4;
    return btrfs_emit(output,stdout)==0 ? 5 : 0;
}
