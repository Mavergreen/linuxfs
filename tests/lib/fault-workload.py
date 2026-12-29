#!/usr/bin/env python3
# platform: host-agnostic -- the caller supplies a mounted Linux FUSE directory
"""A bounded E3 workload using E2 Worker operations and E2 readback manifests.

usage: fault-workload.py prepare MOUNT OUT
       fault-workload.py exercise MOUNT ARM OUT read|write|flush FAULT_LOG N
OUT is outside MOUNT. A prepared image is copied for each injected call.
"""
import hashlib
import json
import os
import sys
import time

import fsmodel

SIZE = 4096


def saved(path, value):
    tmp = path + '.new'
    with open(tmp, 'w') as stream:
        json.dump(value, stream, sort_keys=True)
        stream.write('\n')
    os.replace(tmp, path)


def sync_dir(path):
    fd = os.open(path, os.O_RDONLY | getattr(os, 'O_DIRECTORY', 0))
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def expected(root, name, tag):
    content = fsmodel.filler(tag, 0, SIZE)
    return {'version': 1, 'root': root, 'fs': 'ext4', 'where': 'fault-ext4',
            'entries': {name: {'kind': 'f', 'size': SIZE,
                               'sha256': hashlib.sha256(content).hexdigest()}}}


def big(worker, path, flag, tag):
    how, value = worker.run(('big', path, flag, 0, SIZE, tag, True))
    if how != 'ok':
        return {'stage': 'operation', 'error': value, 'done': 0}
    stage, error, done = value
    return {'stage': stage, 'error': error, 'done': done}


def prepare(mount, out):
    worker = fsmodel.Worker(mount, None, 'user.')
    for directory in ('safe', 'work', 'after'):
        os.mkdir(os.path.join(mount, directory))
    for path, tag in (('safe/pre', 1), ('work/target', 2)):
        result = big(worker, path, 'new', tag)
        if result != {'stage': None, 'error': None, 'done': SIZE}:
            raise RuntimeError('preparing %s failed: %r' % (path, result))
    for directory in ('safe', 'work', 'after', ''):
        sync_dir(os.path.join(mount, directory))
    saved(os.path.join(out, 'safe.json'), expected('safe', 'pre', 1))


def followup(worker):
    observed = []
    opened = worker.run(('open', 'probe', 'work/target', 'r'))
    observed.append(['open', opened[0], opened[1]])
    if opened[0] == 'ok':
        for operation in ('fsync', 'close'):
            result = worker.run((operation, 'probe'))
            observed.append([operation, result[0], result[1]])
    return observed


def visible(outcome, nth):
    calls = outcome['fault_calls']
    target_end = calls['after_target']
    followup_end = calls['after_followup']
    post_end = calls['after_post']
    if not (0 <= target_end <= followup_end <= post_end and 1 <= nth <= post_end):
        return False
    fault = outcome['target']
    if nth <= target_end:
        if fault['error'] in ('EIO', 'ENOSPC'):
            return True
        if outcome['operation'] == 'read':
            return False
    if nth <= followup_end and outcome['operation'] != 'read':
        return any(how == 'err' and result in ('EIO', 'ENOSPC')
                   for _, how, result in outcome['followup'])
    if nth > followup_end:
        return outcome['post']['error'] in ('EIO', 'ENOSPC')
    return False


def log_count(path):
    for _ in range(20):
        try:
            with open(path, 'rb') as stream:
                content = stream.read()
        except FileNotFoundError:
            return 0
        if not content or content.endswith(b'\n'):
            return content.count(b'\n')
        time.sleep(.01)
    raise RuntimeError('incomplete fault log while marking workload phase')


def exercise(mount, arm, out, operation, log, nth):
    worker = fsmodel.Worker(mount, None, 'user.')
    fd = os.open(arm, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    os.close(fd)
    if operation == 'read':
        how, value = worker.run(('slurp', 'work/target'))
        target = {'stage': None if how == 'ok' else 'read',
                  'error': None if how == 'ok' else value,
                  'done': len(value) if how == 'ok' else 0}
        if how == 'ok':
            target['sha256'] = hashlib.sha256(value).hexdigest()
            target['expected_sha256'] = hashlib.sha256(fsmodel.filler(2, 0, SIZE)).hexdigest()
            target['bytes_match'] = target['sha256'] == target['expected_sha256']
    else:
        target = big(worker, 'work/target', 'old', 3)
    after_target = log_count(log)
    next_calls = followup(worker)
    after_followup = log_count(log)
    result = {'operation': operation, 'target': target, 'followup': next_calls}
    post = big(worker, 'after/post', 'new', 4)
    if post == {'stage': None, 'error': None, 'done': SIZE}:
        try:
            sync_dir(os.path.join(mount, 'after'))
        except OSError as e:
            post = {'stage': 'directory sync', 'error': fsmodel.errname(e.errno), 'done': SIZE}
        else:
            saved(os.path.join(out, 'after.json'), expected('after', 'post', 4))
    result['post'] = post
    result['fault_calls'] = {'after_target': after_target,
                             'after_followup': after_followup,
                             'after_post': log_count(log)}
    result['visible_error'] = visible(result, nth)
    saved(os.path.join(out, 'outcome.json'), result)
    return 0 if result['visible_error'] else 1


def main(argv):
    if len(argv) == 4 and argv[1] == 'prepare':
        prepare(argv[2], argv[3])
        return 0
    if len(argv) == 8 and argv[1] == 'exercise' and argv[5] in ('read', 'write', 'flush'):
        return exercise(argv[2], argv[3], argv[4], argv[5], argv[6], int(argv[7]))
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == '__main__':
    try:
        sys.exit(main(sys.argv))
    except (OSError, IOError, RuntimeError) as error:
        print('fault-workload: %s' % error, file=sys.stderr)
        sys.exit(1)
