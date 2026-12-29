#!/usr/bin/python
# platform: host-agnostic
"""Write or verify the exact detached image and manifest set: MODE DIR FS [WHERE]."""
from __future__ import print_function
import hashlib
import json
import os
import re
import stat
import sys


def digest(path):
    if not stat.S_ISREG(os.lstat(path).st_mode):
        raise ValueError('bundle member is not a regular file: ' + path)
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        while True:
            part = f.read(1 << 20)
            if not part:
                break
            h.update(part)
    return h.hexdigest()


def inventory(directory, fs, where):
    pair = os.path.join(directory, 'manifests', where)
    names = sorted(os.listdir(pair))
    if not names or any(not name.endswith('.json') or '/' in name for name in names):
        raise ValueError('manifest set is empty or has unexpected members')
    return {'version': 2, 'fs': fs, 'where': where,
            'image': digest(os.path.join(directory, where + '.img.gz')),
            'manifests': {name: digest(os.path.join(pair, name)) for name in names}}


def main(args):
    if len(args) not in (4, 5) or args[1] not in ('write', 'check') or not re.match(r'^[a-z0-9]+(?:-[a-z0-9]+)*$', args[3]):
        print('usage: model-bundle.py write|check EVIDENCE FS [WHERE]', file=sys.stderr)
        return 2
    mode, directory, fs = args[1:4]
    where = args[4] if len(args) == 5 else 'linux-' + fs
    if not re.match(r'^[a-z0-9]+(?:-[a-z0-9]+)*$', where):
        print('model-bundle.py: invalid mount identity', file=sys.stderr)
        return 2
    sidecar = os.path.join(directory, where + '.bundle.json')
    try:
        actual = inventory(directory, fs, where)
        if mode == 'write':
            tmp = sidecar + '.new'
            with open(tmp, 'wb') as f:
                f.write((json.dumps(actual, sort_keys=True) + '\n').encode('utf-8'))
            os.rename(tmp, sidecar)
        else:
            with open(sidecar, 'rb') as f:
                expected = json.loads(f.read().decode('utf-8'))
            if actual != expected:
                raise ValueError('image or exact manifest set differs from checked bundle')
    except (OSError, ValueError, TypeError) as e:
        print('model-bundle.py: ' + str(e), file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
