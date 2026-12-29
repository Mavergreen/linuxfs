/* A controlled disk-file write trace for record-shim-test.sh. */
#define _GNU_SOURCE
#include <fcntl.h>
#include <dlfcn.h>
#include <string.h>
#include <sys/wait.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/uio.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	int image, other;
	struct iovec v[2] = { { (void *)"de", 2 }, { (void *)"fgh", 3 } };
	void (*ack)(char, unsigned long long) = NULL;
	void (*bind)(char, unsigned long long, const char *) = NULL;
	void (*unbind)(char, unsigned long long) = NULL;
	if (argc == 3 && strcmp(argv[1], "exec-write") == 0) {
		(void)pwrite(atoi(argv[2]), "x", 1, 0);
		return 0;
	}
	if (argc == 5 && (strcmp(argv[4], "acks") == 0 ||
	                  strcmp(argv[4], "rename-recreate-acks") == 0)) {
		ack = dlsym(RTLD_DEFAULT, "linuxfs_record_ack");
		bind = dlsym(RTLD_DEFAULT, "linuxfs_record_handle");
		unbind = dlsym(RTLD_DEFAULT, "linuxfs_record_release");
		if (!ack || !bind || !unbind)
			return 3;
	}
	if (argc == 5 && strcmp(argv[4], "fork") != 0 &&
	    strcmp(argv[4], "fork-before-pin") != 0 &&
	    strcmp(argv[4], "fork-exec") != 0 &&
	    strcmp(argv[4], "owner-exec") != 0 && !ack)
		return 2;
	if ((argc != 3 && argc != 4 && argc != 5) || (image = open(argv[1], O_RDWR)) < 0 || (other = open(argv[2], O_RDWR)) < 0)
		return 2;
	if (argc == 5 && strcmp(argv[4], "rename-recreate-acks") == 0) {
		int replacement;
		bind('f', (unsigned long long)image, "/doc0");
		if (rename(argv[1], argv[3]) ||
		    (replacement = open(argv[1], O_RDWR | O_CREAT | O_EXCL, 0600)) < 0)
			return 1;
		bind('f', (unsigned long long)replacement, "/doc0");
		ack('f', (unsigned long long)image);
		ack('f', (unsigned long long)replacement);
		unbind('f', (unsigned long long)replacement);
		unbind('f', (unsigned long long)image);
		return close(image) || close(replacement) || close(other);
	}
	if (ack) {
		bind('f', (unsigned long long)image, "/doc0");
		bind('d', 42, "/");
	}
	if (argc == 5 && strcmp(argv[4], "fork-before-pin") == 0) {
		int status;
		pid_t child;
		if (rename(argv[1], argv[3]))
			return 1;
		child = fork();
		if (child < 0)
			return 1;
		if (!child) {
			(void)pwrite(image, "x", 1, 0);
			_exit(0);
		}
		if (waitpid(child, &status, 0) != child || !WIFEXITED(status) || WEXITSTATUS(status) != 125)
			return 1;
		return close(image) || close(other);
	}
	if (pwrite(image, "abc", 3, 7) != 3)
		return 1;
	if (argc == 5 && strcmp(argv[4], "owner-exec") == 0) {
		char fdarg[32];
		snprintf(fdarg, sizeof(fdarg), "%d", image);
		execl(argv[0], argv[0], "exec-write", fdarg, (char *)NULL);
		return 3;
	}
	if (argc == 5 && strcmp(argv[4], "fork-exec") == 0) {
		int status;
		char fdarg[32], first;
		pid_t child = fork();
		if (child < 0)
			return 1;
		if (!child) {
			snprintf(fdarg, sizeof(fdarg), "%d", image);
			execl(argv[0], argv[0], "exec-write", fdarg, (char *)NULL);
			_exit(3);
		}
		if (waitpid(child, &status, 0) != child || !WIFEXITED(status) || WEXITSTATUS(status) != 125 ||
		    pread(image, &first, 1, 0) != 1 || first != '\0')
			return 1;
	}
	if (argc == 5 && strcmp(argv[4], "fork") == 0) {
		int status;
		pid_t child = fork();
		if (child < 0)
			return 1;
		if (!child) {
			(void)pwrite(image, "x", 1, 0);
			_exit(0);
		}
		if (waitpid(child, &status, 0) != child || !WIFEXITED(status) || WEXITSTATUS(status) != 125)
			return 1;
	}
	if ((argc == 4 && rename(argv[1], argv[3])) ||
	    pwritev(image, v, 2, 20) != 5 ||
	    pwrite(other, "not-recorded", 12, 3) != 12 || fsync(other) ||
	    fdatasync(image))
		return 1;
	if (ack) ack('f', (unsigned long long)image);
	if (fsync(image)) return 1;
	if (ack) {
		ack('d', 42);
		unbind('d', 42);
		unbind('f', (unsigned long long)image);
	}
	return close(image) || close(other);
}
