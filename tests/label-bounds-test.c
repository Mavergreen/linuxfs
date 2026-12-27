/*
 * No label check reads past the end of the label: each label here ends just before a page that cannot be read, so one byte too many is
 * a signal, which the parent of the process that reads reports. VALID is the check: tools/fsrules.c's, or a generator's own valid_label.
 * usage: label-bounds-test NAME
 */
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>
#ifdef FSRULES
#include "fsrules.h"
static int valid_label(const char *s, size_t max) { (void)max; return fsrules_label_ok("btrfs", s); }
static void rewrite(const char *s) { char o[256]; fsrules_label_fix("btrfs", s, o, sizeof o); fsrules_volname(s, o, sizeof o); }
#else
#include "valid-label.h"
static void rewrite(const char *s) { (void)s; }
#endif

int main(int argc, char **argv)
{
	/* a label; whether it is a good one */
	static const struct { const char *s, *what; int good; } labels[] = {
		{ "a", "one letter", 1 }, { "\xc3\xa9", "a whole 2-byte character", 1 }, { "\xe2\x82\xac", "a whole 3-byte character", 1 },
		{ "\xf0\x9f\x98\x80", "a whole 4-byte character", 1 }, { "a\xc3", "1 of 2 bytes", 0 }, { "a\xe2", "1 of 3 bytes", 0 },
		{ "a\xe2\x82", "2 of 3 bytes", 0 }, { "a\xf0", "1 of 4 bytes", 0 }, { "a\xf0\x9f", "2 of 4 bytes", 0 }, { "a\xf0\x9f\x98", "3 of 4 bytes", 0 },
	};
	size_t page = (size_t)sysconf(_SC_PAGESIZE), i;
	char *two = mmap(NULL, 2 * page, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
	int bad = 0;

	if (argc != 2 || two == MAP_FAILED || mprotect(two + page, page, PROT_NONE))
		return 2;
	for (i = 0; i < sizeof labels / sizeof labels[0]; i++) {
		size_t n = strlen(labels[i].s) + 1;
		char *at = memcpy(two + page - n, labels[i].s, n);
		int st = 0, ok;
		pid_t p = fork();

		if (p == 0) {
			rewrite(at);
			_exit(valid_label(at, 255) ? 1 : 0);
		}
		ok = p > 0 && waitpid(p, &st, 0) == p && WIFEXITED(st) && WEXITSTATUS(st) == labels[i].good;
		printf("%sok - %s: a label that ends in %s is %s, and nothing after it is read (status 0x%x)\n", ok ? "" : "not ", argv[1],
		       labels[i].what, labels[i].good ? "taken" : "refused", (unsigned)st);
		bad |= !ok;
	}
	return bad;
}
