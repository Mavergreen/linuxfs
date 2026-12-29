/* Controlled disk calls for fault-shim-test.sh. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/uio.h>
#include <sys/wait.h>
#include <unistd.h>

static pthread_barrier_t start;
static int threaded_fd;
static int threaded_results[8], threaded_errors[8];

static void *thread_read(void *arg)
{
	int i = (int)(long)arg;
	char byte;
	pthread_barrier_wait(&start);
	errno = 0;
	threaded_results[i] = (int)pread(threaded_fd, &byte, 1, 0);
	threaded_errors[i] = errno;
	return NULL;
}

static long call(const char *op, int fd, int index)
{
	char bytes[4];
	struct iovec v[2] = { { bytes, 2 }, { bytes + 2, 2 } };
	off_t off = 8 + index * 8;
	if (!strcmp(op, "read")) return pread(fd, bytes, sizeof bytes, 0);
	if (!strcmp(op, "readv")) return preadv(fd, v, 2, 0);
	if (!strcmp(op, "write")) return pwrite(fd, "abcd", 4, off);
	if (!strcmp(op, "writev")) {
		v[0].iov_base = (void *)"ab";
		v[1].iov_base = (void *)"cd";
		return pwritev(fd, v, 2, off);
	}
	if (!strcmp(op, "flush")) return fsync(fd);
	if (!strcmp(op, "datasync")) return fdatasync(fd);
	return -2;
}

int main(int argc, char **argv)
{
	int image, other, i;
	long result;
	if (argc != 4 || (image = open(argv[2], O_RDWR)) < 0 ||
	    (other = open(argv[3], O_RDWR)) < 0) return 2;
	if (!strcmp(argv[1], "armed-write")) {
		const char *arm = getenv("LINUXFS_FAULT_ARM");
		int mark;
		if (!arm || pwrite(image, "abcd", 4, 8) != 4) return 11;
		mark = open(arm, O_WRONLY | O_CREAT | O_EXCL, 0600);
		if (mark < 0 || close(mark)) return 12;
		errno = 0;
		result = pwrite(image, "abcd", 4, 16);
		printf("%ld %d\n", result, result < 0 ? errno : 0);
		return close(image) || close(other);
	}
	if (!strcmp(argv[1], "threads-read")) {
		pthread_t threads[8];
		int failed = 0;
		threaded_fd = image;
		if (pthread_barrier_init(&start, NULL, 9)) return 6;
		for (i = 0; i < 8; ++i)
			if (pthread_create(&threads[i], NULL, thread_read, (void *)(long)i)) return 7;
		pthread_barrier_wait(&start);
		for (i = 0; i < 8; ++i) {
			if (pthread_join(threads[i], NULL)) return 8;
			if (threaded_results[i] == -1 && threaded_errors[i] == EIO) ++failed;
			else if (threaded_results[i] != 1) return 9;
		}
		if (failed != 1) return 10;
		puts("one of eight reads failed with EIO");
		return close(image) || close(other);
	}
	if (!strcmp(argv[1], "fork-write")) {
		int status;
		pid_t child = fork();
		if (child < 0) return 4;
		if (!child) {
			(void)pwrite(image, "abcd", 4, 8);
			_exit(0);
		}
		if (waitpid(child, &status, 0) != child || !WIFEXITED(status) || WEXITSTATUS(status) != 125)
			return 5;
		return close(image) || close(other);
	}
	if (!strcmp(argv[1], "read-control")) {
		unsigned char bytes[4];
		ssize_t got;
		for (i = 0; i < 2; ++i) {
			errno = 0;
			got = pread(image, bytes, sizeof bytes, 0);
			printf("%zd %d %d\n", got, got < 0 ? errno : 0,
			       got > 0 ? bytes[0] : -1);
		}
		return close(image) || close(other);
	}
	if (call(argv[1], other, 0) < 0) return 3;
	for (i = 0; i < 2; ++i) {
		errno = 0;
		result = call(argv[1], image, i);
		printf("%ld %d\n", result, result < 0 ? errno : 0);
	}
	return close(image) || close(other);
}
