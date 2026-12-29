#!/usr/bin/python
# -*- coding: utf-8 -*-
# platform: macOS-only -- normal mode requires Darwin and an HFS+ control volume; self-test uses ordinary folders
"""Compare raw errno from one committed model operation list on HFS+ and linuxfs.

usage: model-errno-darwin.py CONTROL MOUNT FILE.ops LOG.json [--self-test]
The self-test mode checks the comparator on ordinary temporary folders; the
guest path requires a distinct mounted volume and an HFS control filesystem.
"""
from __future__ import print_function
import errno
import imp
import json
import os
import shutil
import subprocess
import sys
import tempfile


def exercise(model, folder, ops):
    base = tempfile.mkdtemp(prefix='model-errno.', dir=folder)
    # Worker.path joins Unicode names before encoding. Python 2.7 otherwise
    # decodes this UTF-8 mount path as ASCII when its name contains Café.
    worker = model.Worker(base.decode('utf-8') if sys.version_info[0] == 2 else base,
                          None, 'user.')
    answers = []
    try:
        for op in ops:
            if len(op) < 2 or op[0] != 0 or op[1] not in ('mkdir', 'unlink', 'put', 'rename', 'rmdir'):
                raise ValueError('parity fixture contains an unsupported operation')
            try:
                getattr(worker, 'do_' + op[1])(*op[2:])
                answers.append(0)
            except (OSError, IOError) as e:
                answers.append(e.errno)
    finally:
        shutil.rmtree(base)
    return answers


def parity(control, mounted, expected):
    return control == expected and mounted == control


def main(argv):
    if len(argv) not in (5, 6) or len(argv) == 6 and argv[5] != '--self-test':
        print(__doc__, file=sys.stderr)
        return 2
    control, mounted, opsfile, output = argv[1:5]
    self_test = len(argv) == 6
    try:
        if not self_test:
            if sys.platform != 'darwin' or os.stat(control).st_dev == os.stat(mounted).st_dev:
                raise ValueError('the HFS control and linuxfs mount must be distinct Mac volumes')
            kind = subprocess.check_output(['/usr/bin/stat', '-f', '%T', control]).strip().lower()
            if b'hfs' not in kind:
                raise ValueError('control is not an HFS filesystem: ' + repr(kind))
        model = imp.load_source('fsmodel_for_errno', os.path.join(os.path.dirname(__file__), 'fsmodel.py'))
        head, ops = model.ops_read(opsfile)
        if head.get('procs') != 1 or len(ops) != 8:
            raise ValueError('expected the committed eight-operation one-process fixture')
        a = exercise(model, control, ops)
        b = exercise(model, mounted, ops)
        with open(output, 'wb') as f:
            f.write(json.dumps({'version': 1, 'operations': ops, 'hfs_errno': a, 'linuxfs_errno': b}, sort_keys=True).encode('utf-8'))
        expected = [0, errno.EEXIST, errno.ENOENT, 0, 0, errno.ENOENT, 0, 0]
        good = parity(a, b, expected)
        if self_test:
            good = good and not parity(a, b[:-1] + [errno.EIO], expected)
        label = 'raw errno fixture and mismatch detector' if self_test else 'raw errno for eight model operations agrees with HFS+'
        print('%sok 1 - %s' % ('' if good else 'not ', label))
        if not good:
            print('# HFS+ %r; linuxfs %r; expected %r' % (a, b, expected))
        print('1..1')
        return 0 if good else 1
    except (OSError, IOError, ValueError, KeyError, TypeError) as e:
        print('not ok 1 - raw errno parity: %s' % e)
        print('1..1')
        return 1


if __name__ == '__main__':
    sys.exit(main(sys.argv))
