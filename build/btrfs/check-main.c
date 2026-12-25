/* spec: tools/fsrules.c fsrules_checker -- only `btrfs check --readonly DEV`, as First Aid's Verify runs it: this build never repairs */
#include "kerncompat.h"
#include "cmds/commands.h"

int main(int argc, char **argv)
{
	if (argc != 4 || strcmp(argv[1], "check") != 0 || strcmp(argv[2], "--readonly") != 0 || argv[3][0] == '-') {
		fprintf(stderr, "usage: btrfs check --readonly <device>\n");
		return 1;
	}
	return cmd_struct_check.fn(&cmd_struct_check, argc - 1, argv + 1);
}
