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


def verify_read_control(path, detail, wanted, mode):
    if mode not in ('sticky', 'poison') or wanted < 1:
        raise ValueError('invalid read control')
    with open(path, encoding='ascii') as stream:
        calls = [line.split() for line in stream]
    with open(detail, encoding='ascii') as stream:
        reads = [line.split() for line in stream]
    if len(calls) != len(reads) or wanted >= len(calls):
        raise ValueError('missing selected call or controlled retry')
    span = None
    controlled = 0
    for ordinal, (call, read) in enumerate(zip(calls, reads), 1):
        if (len(call) != 3 or call[:2] != [str(ordinal), 'read'] or
                len(read) != 6 or read[:2] != [str(ordinal), 'read']):
            raise ValueError('invalid control trace at ordinal %d' % ordinal)
        offset, length, returned, error = (int(field) for field in read[2:])
        if ordinal == wanted:
            span = (offset, length)
            expected = 'EIO'
            if returned != -1 or error != 5:
                raise ValueError('selected read did not return EIO')
        elif ordinal > wanted and (offset, length) == span:
            expected = 'CONTROL_EIO' if mode == 'sticky' else 'CONTROL_POISON'
            if mode == 'sticky' and (returned != -1 or error != 5):
                raise ValueError('sticky retry returned data')
            if mode == 'poison' and (returned != length or error != 0):
                raise ValueError('poison retry did not return a full read')
            controlled += 1
        else:
            expected = 'NO_FAULT'
        if call[2] != expected:
            raise ValueError('wrong control effect at ordinal %d' % ordinal)
    if not controlled:
        raise ValueError('controlled retry was never reached')
    return len(calls)


if __name__ == '__main__':
    try:
        if len(sys.argv) == 6 and sys.argv[1] == 'verify-control':
            count = verify_read_control(sys.argv[2], sys.argv[3], int(sys.argv[4]), sys.argv[5])
            print('fault-log: %d calls; controlled %s retry after %d' %
                  (count, sys.argv[5], int(sys.argv[4])))
        elif len(sys.argv) == 7 and sys.argv[1] == 'verify':
            expected = {'eio': 'EIO', 'enospc': 'ENOSPC', 'short': 'SHORT'}
            if expected.get(sys.argv[5]) != sys.argv[6]:
                raise ValueError('action and result disagree')
            count = verify(sys.argv[2], sys.argv[3], int(sys.argv[4]), sys.argv[6])
            print('fault-log: %d calls; selected %s at %d' %
                  (count, sys.argv[6], int(sys.argv[4])))
        else:
            raise ValueError(__doc__)
    except (OSError, ValueError) as exc:
        print('fault-log.py: %s' % exc, file=sys.stderr)
        sys.exit(1)
