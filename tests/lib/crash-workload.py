#!/usr/bin/env python3
# platform: Linux FUSE -- seedable E1 workload with acknowledged durability checkpoints
"""crash-workload.py MOUNT TRACE CHECKPOINTS SEED

CHECKPOINTS is written outside the mounted image. Each checkpoint includes the
recorder byte position after file and directory fsync return and the complete
set of names and contents promised at that point. A replay driver maps that
position to a complete record prefix before judging the cut image.
"""
import hashlib
import json
import os
import random
import subprocess
import sys
import time


def main(mount, trace, output, seed):
    rng = random.Random(seed)
    state = {}
    checkpoints = []

    def content():
        return bytes(rng.getrandbits(8) for _ in range(4096))

    def sync_dir(path):
        fd = os.open(path, os.O_RDONLY)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)

    def checkpoint(label):
        # The daemon writes a header and payload separately. Parse a complete
        # snapshot; never save a byte position in the middle of a live record.
        size = None
        driver = os.path.join(os.path.dirname(__file__), 'crash-log.py')
        for _ in range(50):
            try:
                summary = subprocess.check_output([sys.executable, driver, 'summary', trace],
                                                  stderr=subprocess.PIPE)
                size = json.loads(summary.decode('utf-8'))['bytes']
                break
            except (OSError, subprocess.CalledProcessError):
                time.sleep(0.1)
        if size is None:
            raise RuntimeError('recorder did not produce a complete checkpoint after fsync')
        checkpoints.append({'label': label, 'record_bytes': size,
                            'files': dict((name, hashlib.sha256(data).hexdigest())
                                          for name, data in sorted(state.items()))})

    doc0 = content()
    with open(os.path.join(mount, 'doc0'), 'wb') as f:
        f.write(doc0)
        f.flush()
        os.fsync(f.fileno())
    sync_dir(mount)
    state['doc0'] = doc0
    checkpoint('doc0 saved')

    os.mkdir(os.path.join(mount, 'sub'))
    sync_dir(mount)
    checkpoint('sub created')

    os.rename(os.path.join(mount, 'doc0'), os.path.join(mount, 'sub', 'doc0'))
    sync_dir(os.path.join(mount, 'sub'))
    sync_dir(mount)
    state['sub/doc0'] = state.pop('doc0')
    checkpoint('doc0 renamed and saved')

    doc1 = content()
    with open(os.path.join(mount, 'doc1'), 'wb') as f:
        f.write(doc1)
        f.flush()
        os.fsync(f.fileno())
    sync_dir(mount)
    state['doc1'] = doc1
    checkpoint('doc1 saved')

    with open(output, 'x') as f:
        json.dump({'seed': seed, 'checkpoints': checkpoints}, f, sort_keys=True)
        f.write('\n')


if __name__ == '__main__':
    if len(sys.argv) != 5:
        raise SystemExit(__doc__)
    main(sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]))
