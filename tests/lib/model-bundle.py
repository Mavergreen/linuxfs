#!/usr/bin/env python3
"""Write or verify the exact detached image and manifest set: MODE DIR FS."""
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


def inventory(directory, fs):
    pair = os.path.join(directory, 'manifests', 'linux-' + fs)
    names = sorted(os.listdir(pair))
    if not names or any(not name.endswith('.json') or '/' in name for name in names):
        raise ValueError('manifest set is empty or has unexpected members')
    return {'version': 1, 'fs': fs,
            'image': digest(os.path.join(directory, fs + '.img.gz')),
            'manifests': {name: digest(os.path.join(pair, name)) for name in names}}


def main(args):
    if len(args) != 4 or args[1] not in ('write', 'check') or not re.fullmatch(r'[a-z0-9]+(?:-[a-z0-9]+)*', args[3]):
        print('usage: model-bundle.py write|check EVIDENCE FS', file=sys.stderr)
        return 2
    mode, directory, fs = args[1:]
    sidecar = os.path.join(directory, fs + '.bundle.json')
    try:
        actual = inventory(directory, fs)
        if mode == 'write':
            tmp = sidecar + '.new'
            with open(tmp, 'w', encoding='utf-8') as f:
                json.dump(actual, f, sort_keys=True)
                f.write('\n')
            os.replace(tmp, sidecar)
        else:
            with open(sidecar, encoding='utf-8') as f:
                expected = json.load(f)
            if actual != expected:
                raise ValueError('image or exact manifest set differs from checked bundle')
    except (OSError, ValueError, TypeError) as e:
        print('model-bundle.py: ' + str(e), file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
