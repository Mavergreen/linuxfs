"""Verify a dry exclusive formatter-time observation against independent guest records."""
import hashlib
import re
from pathlib import Path
import sys

argv_check = __import__('check-btrfs-argv')
one = argv_check.one
LENGTH = 524208 * 512


def check(run, guard, log, receipt, observed=None):
    tag = 'locked-blank' if observed is None else 'locked-content'
    leaf, start, sectors = argv_check.check(guard, log, receipt)
    if (start, sectors) != (40, 524208) or not leaf.endswith('s1'):
        raise ValueError('unexpected GPT extent')
    name, parent = one(r'^before identity (disk[0-9]+) (0x[0-9a-f]+)$', log)
    after = one(r'^after identity (disk[0-9]+) (0x[0-9a-f]+) (0x[0-9a-f]+)$', log)
    if (name, parent) != after[:2] or leaf != name+'s1':
        raise ValueError('changed parent')
    if receipt.count(tag+' ') != 1 or 'observer failed' in receipt:
        raise ValueError('missing, failed or duplicate observation')
    fields = one(tag+r' (.+)$', receipt).split()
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
    if observed is not None:
        if len(observed)!=LENGTH or hashlib.sha256(observed).hexdigest()!=digest:
            raise ValueError('post-refusal content does not match held view')
        indexes=re.finditer(rb'[^\0]+', observed)
        beginning=end=-1
        total=0
        for match in indexes:
            if beginning<0:
                beginning=match.start()
            end=match.end()-1
            total+=match.end()-match.start()
        if (count,first,last)!=(total,beginning,end):
            raise ValueError('unexpected nonzero bytes')
    elif (count, first, last) != (0, -1, -1) or digest != zero.hexdigest():
        raise ValueError('held slice was not verified blank')
    return leaf, count, first, last, digest


if __name__ == '__main__':
    root = Path('erase-spike-out')
    run = sys.argv[1]
    if (root/'ci-attempt.txt').read_text().strip()!=run:
        sys.exit('wrong CI attempt')
    result = check(run, *[(root/f).read_text() for f in
                         ('writer-guard.txt','btrfs.txt','formatter-argv.txt')],
                   observed=(root/'held.img').read_bytes() if len(sys.argv)==3 else None)
    print('Matched %s length 268394496 nonzero=%d first=%d last=%d SHA-256 %s' % result)
