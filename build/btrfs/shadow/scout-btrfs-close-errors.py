#!/usr/bin/env python3
# platform: host-agnostic
"""Emit the pinned close body for isolated fault tests, not a patched tree."""
from pathlib import Path
import sys

source, mode = sys.argv[1:]
s = Path(source).read_text()
start = 'int close_ctree_fs_info(struct btrfs_fs_info *fs_info)\n'
end = '\nvoid btrfs_mark_buffer_dirty('
assert s.count(start) == s.count(end) == 1
s = s[s.index(start):s.index(end)]
if mode == 'preserve':
    changes = (
        ('\t\tbtrfs_commit_transaction(trans, root);\n',
         '\t\terr = btrfs_commit_transaction(trans, root);\n\t\tif (err)\n\t\t\tgoto skip_commit;\n'),
        ('\t\t\terror("zoned: failed to wipe temporary super blocks: %m");\n',
         '\t\t\terr = ret;\n\t\t\terror("zoned: failed to wipe temporary super blocks: %m");\n'),
        ('\t\tret = write_all_supers(fs_info);\n\t\tif (ret)\n',
         '\t\tret = write_all_supers(fs_info);\n\t\terr = ret;\n\t\tif (ret)\n'),
        ('\tif (fs_info->initial_fd >= 0)\n\t\tclose(fs_info->initial_fd);',
         '\tif (fs_info->initial_fd >= 0 && close(fs_info->initial_fd) < 0 && !ret)\n\t\tret = -errno;'),
    )
    for old, new in changes:
        assert s.count(old) == 1, old
        s = s.replace(old, new)
elif mode != 'upstream':
    sys.exit('mode must be upstream or preserve')
sys.stdout.write(s)
