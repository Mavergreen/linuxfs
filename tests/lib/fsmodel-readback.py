#!/usr/bin/env python3
# platform: host-agnostic
"""Compare a model manifest with a separately mounted, read-only image.

usage: fsmodel-readback.py MANIFEST MOUNT
The manifest's root is one trial folder below MOUNT. No fsmodel or FUSE helper
is imported: this reader checks exact names, kinds and every file byte itself.
"""
import hashlib
import json
import os
import stat
import sys
import unicodedata


def component(name):
    return isinstance(name, str) and name not in ('', '.', '..') and '/' not in name and '\0' not in name


def valid_path(path):
    return isinstance(path, str) and all(component(part) for part in path.split('/'))


def visible(value):
    """Match Worker.do_list/do_readlink: decode UTF-8 with replacement, then NFC."""
    return unicodedata.normalize('NFC', os.fsencode(value).decode('utf-8', 'replace'))


def manifest(path):
    with open(path, encoding='utf-8') as f:
        saved = json.load(f)
    if not isinstance(saved, dict) or saved.get('version') != 1 or not component(saved.get('root')):
        raise ValueError('invalid version or root')
    entries = saved.get('entries')
    if not isinstance(entries, dict):
        raise ValueError('no entries object')
    for path, expected in entries.items():
        if not valid_path(path) or not isinstance(expected, dict):
            raise ValueError('invalid entry path or value')
        kind = expected.get('kind')
        if kind == 'f':
            size, digest = expected.get('size'), expected.get('sha256')
            if not isinstance(size, int) or isinstance(size, bool) or size < 0 or not isinstance(digest, str) or len(digest) != 64 or any(c not in '0123456789abcdef' for c in digest):
                raise ValueError('invalid file size or digest: ' + path)
        elif kind == 'l':
            if not isinstance(expected.get('target'), str):
                raise ValueError('invalid symlink target: ' + path)
        elif kind != 'd':
            raise ValueError('invalid kind: ' + path)
    return saved


def actual_tree(root):
    found = {}

    def visit(folder, prefix):
        with os.scandir(folder) as children:
            for child in children:
                shown = visible(child.name)
                name = prefix + '/' + shown if prefix else shown
                if name in found:
                    raise ValueError('two disk names normalize to the same path: ' + name)
                info = child.stat(follow_symlinks=False)
                if stat.S_ISDIR(info.st_mode):
                    found[name] = {'kind': 'd'}
                    visit(child.path, name)
                elif stat.S_ISLNK(info.st_mode):
                    found[name] = {'kind': 'l', 'target': visible(os.readlink(child.path))}
                elif stat.S_ISREG(info.st_mode):
                    flags = os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0)
                    fd = os.open(child.path, flags)
                    digest, size = hashlib.sha256(), 0
                    with os.fdopen(fd, 'rb') as f:
                        if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
                            raise OSError('file changed kind while reading: ' + name)
                        while True:
                            part = f.read(1 << 20)
                            if not part:
                                break
                            digest.update(part)
                            size += len(part)
                    found[name] = {'kind': 'f', 'size': size, 'sha256': digest.hexdigest()}
                else:
                    found[name] = {'kind': 'special'}

    if not stat.S_ISDIR(os.lstat(root).st_mode):
        raise OSError('trial root is not a directory')
    visit(root, '')
    return found


def check(manifest_path, mount):
    saved = manifest(manifest_path)
    found = actual_tree(os.path.join(mount, saved['root']))
    expected = saved['entries']
    errors = []
    for path in sorted(set(found) | set(expected)):
        if path not in expected:
            errors.append('%s: extra name' % path)
        elif path not in found:
            errors.append('%s: missing name' % path)
        elif found[path] != expected[path]:
            errors.append('%s: got %s, expected %s' % (path, found[path], expected[path]))
    return errors


def main(argv):
    if len(argv) != 3:
        print('usage: fsmodel-readback.py MANIFEST MOUNT', file=sys.stderr)
        return 2
    try:
        errors = check(argv[1], argv[2])
    except (IOError, OSError, ValueError, TypeError) as e:
        errors = [str(e)]
    for e in errors[:20]:
        print('# ' + e)
    print('%sok 1 - independent model tree and byte readback' % ('not ' if errors else ''))
    print('1..1')
    return 1 if errors else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
