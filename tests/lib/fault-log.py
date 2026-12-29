#!/usr/bin/env python3
# platform: host-agnostic -- verify a targeted E3 disk-call log
"""fault-log.py verify LOG OP N ACTION RESULT"""
import sys


def verify(path, op, wanted, result):
    if op not in ('read', 'write', 'flush') or result not in ('EIO', 'ENOSPC', 'SHORT') or wanted < 1:
        raise ValueError('invalid expected fault')
    with open(path, 'rb') as f:
        lines = f.readlines()
    if not lines or not lines[-1].endswith(b'\n'):
        raise ValueError('missing or incomplete fault log')
    for ordinal, raw in enumerate(lines, 1):
        expected = ('%d %s %s\n' % (ordinal, op, result if ordinal == wanted else 'NO_FAULT')).encode('ascii')
        if raw != expected:
            raise ValueError('wrong call or injection at ordinal %d: %r' % (ordinal, raw))
    if wanted > len(lines):
        raise ValueError('requested ordinal %d was never reached (%d calls)' % (wanted, len(lines)))
    return len(lines)


if __name__ == '__main__':
    try:
        if len(sys.argv) != 7 or sys.argv[1] != 'verify':
            raise ValueError(__doc__)
        expected = {'eio': 'EIO', 'enospc': 'ENOSPC', 'short': 'SHORT'}
        if expected.get(sys.argv[5]) != sys.argv[6]:
            raise ValueError('action and result disagree')
        count = verify(sys.argv[2], sys.argv[3], int(sys.argv[4]), sys.argv[6])
        print('fault-log: %d calls; selected %s at %d' % (count, sys.argv[6], int(sys.argv[4])))
    except (OSError, ValueError) as exc:
        print('fault-log.py: %s' % exc, file=sys.stderr)
        sys.exit(1)
