#!/usr/bin/env python3
# platform: host-agnostic
"""Narrow the pinned source's common/ files as the mkfs scout (argv[1]) does, without its mkfs-only rewrites; let
open_ctree take a character device, as 10.9's raw disks are /dev/rdiskN (CI run 51776233394, job 160072109352: "not a
regular file or block device: /dev/rdisk3s1"); and size the device as check-darwin.c does, since lseek(SEEK_END) on a
10.9 raw disk is 0 (CI run 51784619638, job 160099258575: "superblock bytenr 65536 is larger than device size 0")."""
import sys
from pathlib import Path

src = open(sys.argv[1]).read()
start = src.index('def swap(')
end = src.index('narrow_paths()\n') + len('narrow_paths()\n')
exec(compile('from pathlib import Path\n' + src[start:end], sys.argv[1], 'exec'))

p = Path('kernel-shared/disk-io.c')
s = p.read_text()
old = '((st.st_mode & S_IFMT) == S_IFBLK)))'
assert s.count(old) == 1, old
s = s.replace(old, '((st.st_mode & S_IFMT) == S_IFBLK) || ((st.st_mode & S_IFMT) == S_IFCHR)))')
old = 'seek_ret = lseek(fd, 0, SEEK_END);'
assert s.count(old) == 1, old
p.write_text(s.replace(old, 'seek_ret = btrfs_check_darwin_size(fd);'))
