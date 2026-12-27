#!/usr/bin/env python
"""usage: swap-link.py KEXT-EXECUTABLE -- a trial fix, in place: fuse_biglock_vnop_link calls fuse_node_lock2(folder, file), as unlink and rmdir do,
where upstream's calls it (file, folder). lock2 looks for a parent in its first argument only."""
import sys
p = sys.argv[1]
b = open(p, 'rb').read()
#      mov rdi,r15  mov rsi,r13  mov edx,2       call fuse_node_lock2
old = b'\x4c\x89\xff\x4c\x89\xee\xba\x02\x00\x00\x00\xe8\x01\x97\xff\xff'
new = b'\x4c\x89\xef\x4c\x89\xfe' + old[6:]
if b.count(old) != 1:
    sys.exit('swap-link: found the call %d times, not once' % b.count(old))
open(p, 'wb').write(b.replace(old, new))
print('swap-link: patched at file offset %#x' % b.index(old))
