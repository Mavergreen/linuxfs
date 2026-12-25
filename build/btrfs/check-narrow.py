#!/usr/bin/env python3
# platform: host-agnostic
"""Narrow the pinned source's common/ files as the mkfs scout (argv[1]) does, without its mkfs-only rewrites."""
import sys

src = open(sys.argv[1]).read()
start = src.index('def swap(')
end = src.index('narrow_paths()\n') + len('narrow_paths()\n')
exec(compile('from pathlib import Path\n' + src[start:end], sys.argv[1], 'exec'))
