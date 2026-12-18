"""Verify a read-only formatter-time observation against independent guest records."""
import hashlib
from pathlib import Path
import sys

argv_check = __import__('check-btrfs-argv')
one = argv_check.one
LENGTH = 524208 * 512


def check(run, guard, log, receipt):
    leaf, start, sectors = argv_check.check(guard, log, receipt)
    if (start, sectors) != (40, 524208) or not leaf.endswith('s1'):
        raise ValueError('unexpected GPT extent')
    name, parent = one(r'^before identity (disk[0-9]+) (0x[0-9a-f]+)$', log)
    after = one(r'^after identity (disk[0-9]+) (0x[0-9a-f]+) (0x[0-9a-f]+)$', log)
    if (name, parent) != after[:2] or leaf != name+'s1':
        raise ValueError('changed parent')
    if receipt.count('slice-observation ') != 1 or 'observer failed' in receipt:
        raise ValueError('missing, failed or duplicate observation')
    fields = one(r'slice-observation (.+)$', receipt).split()
    if len(fields) != 10 or fields[:2] != [run, '/dev/r'+leaf]:
        raise ValueError('stale or misdirected observation')
    ids = [int(i,16) for i in fields[2:4]]
    if ids != [int(i,16) for i in after[1:]] or min(ids)<=0 or ids[0]==ids[1]:
        raise ValueError('firmware and registry identity mismatch')
    base, length, count, first, last = map(int, fields[4:9])
    if (base,length) != (start*512,LENGTH):
        raise ValueError('firmware and GPT extent mismatch')
    digest = fields[9]
    if len(digest)!=64 or len(bytes.fromhex(digest))!=32:
        raise ValueError('invalid content digest')
    zero = hashlib.sha256()
    chunk = bytes(1 << 20)
    for offset in range(0,LENGTH,len(chunk)):
        zero.update(chunk[:LENGTH-offset])
    if (count==0) != (digest==zero.hexdigest()):
        raise ValueError('digest and blank observation disagree')
    if count==0:
        if (first,last)!=(-1,-1):
            raise ValueError('inconsistent blank result')
    elif not (0<=first<=last<LENGTH and 1<=count<=last-first+1 and (count==1)==(first==last)):
        raise ValueError('invalid nonzero range')
    return leaf, count, first, last, digest


if __name__ == '__main__':
    root = Path('erase-spike-out')
    run = sys.argv[1]
    if (root/'ci-attempt.txt').read_text().strip()!=run:
        sys.exit('wrong CI attempt')
    result = check(run, *[(root/f).read_text() for f in
                         ('writer-guard.txt','btrfs.txt','formatter-argv.txt')])
    print('Matched %s length 268394496 nonzero=%d first=%d last=%d SHA-256 %s' % result)
