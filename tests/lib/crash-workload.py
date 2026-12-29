#!/usr/bin/env python3
# platform: host-agnostic -- seedable E1 workload with acknowledged durability checkpoints
"""crash-workload.py MOUNT TRACE CHECKPOINTS SEED

CHECKPOINTS is written outside the mounted image. Each checkpoint names the
ordinal of its completed FUSE fsync/fsyncdir callback and the complete set of
names and contents promised at that point. The replay driver locates that A
marker in the recorder trace, without sampling the trace after syscall return.
"""
import hashlib
import json
import os
import random
import sys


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

    def checkpoint(label, ack_ordinal):
        checkpoints.append({'label': label, 'ack_ordinal': ack_ordinal,
                            'files': dict((name, hashlib.sha256(data).hexdigest())
                                          for name, data in sorted(state.items()))})

    doc0 = content()
    with open(os.path.join(mount, 'doc0'), 'wb') as f:
        f.write(doc0)
        f.flush()
        os.fsync(f.fileno())
        sync_dir(mount)
        state['doc0'] = doc0
        checkpoint('doc0 saved', 2)

        os.mkdir(os.path.join(mount, 'sub'))
        sync_dir(mount)
        checkpoint('sub created', 3)

        os.rename(os.path.join(mount, 'doc0'), os.path.join(mount, 'sub', 'doc0'))
        # The same open handle must still identify doc0 after its path moves.
        os.fsync(f.fileno())
        sync_dir(os.path.join(mount, 'sub'))
        sync_dir(mount)
        state['sub/doc0'] = state.pop('doc0')
        checkpoint('doc0 renamed and saved', 6)

        # Recreate the old name while the renamed file is still open. Both
        # files opened as /doc0, so their fsyncs need distinct open tokens.
        doc1 = content()
        with open(os.path.join(mount, 'doc0'), 'wb') as new_doc:
            new_doc.write(doc1)
            new_doc.flush()
            os.fsync(new_doc.fileno())
        os.rename(os.path.join(mount, 'doc0'), os.path.join(mount, 'doc1'))
        sync_dir(mount)
        state['doc1'] = doc1
        checkpoint('doc1 saved', 8)

    with open(output, 'x') as f:
        json.dump({'seed': seed, 'checkpoints': checkpoints}, f, sort_keys=True)
        f.write('\n')


if __name__ == '__main__':
    if len(sys.argv) != 5:
        raise SystemExit(__doc__)
    main(sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]))
