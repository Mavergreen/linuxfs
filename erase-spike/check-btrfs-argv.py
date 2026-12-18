"""Correlate the refusing formatter receipt with the guest's after-layout."""
from pathlib import Path
import re

GUID = '0FC63DAF-8483-4772-8E79-3D69D8477DE4'


def one(pattern, text):
    hits = re.findall(pattern, text, re.M)
    if len(hits) != 1:
        raise ValueError('missing or repeated evidence for ' + pattern)
    return hits[0]


def check(guard, log, receipt):
    name = one(r'^positive control recorded exactly one call, to (disk[0-9]+)$', guard)
    before, after = log.split('=== after diskutil list ===')
    if one(r'^/dev/(disk[0-9]+)$', before) != name or one(r'^/dev/(disk[0-9]+)$', after) != name:
        raise ValueError('diskutil list target mismatch')
    if 'observing eraseVolume' in before:
        one(r'^observing eraseVolume on /dev/'+name+r's1$', before)
        one(r'^diskutil eraseVolume exit: [1-9][0-9]*$', before)
    elif one(r'^Started erase on (disk[0-9]+)$', before) != name:
        raise ValueError('erase target mismatch')
    one(r'^Erase Spike: stub refused to format$', before)
    if 'observing eraseVolume' not in before:
        one(r'^diskutil eraseDisk exit: [1-9][0-9]*$', before)
    layout = after.split('=== after GPT ===')
    if len(layout) != 2 or not layout[1].endswith('after GPT exit: 0\n'):
        raise ValueError('incomplete after-layout')
    start, sectors, index = one(r'^[ \t]*([0-9]+)[ \t]+([0-9]+)[ \t]+([1-9][0-9]*)'
                                r'[ \t]+GPT part - ' + GUID + r'[ \t]*$', layout[1])
    if not int(start) or not int(sectors) or int(start)+int(sectors)>524288:
        raise ValueError('invalid scratch extent')
    leaf = name+'s'+index
    one(r'^[ \t]*'+index+r':[ \t]+'+GUID+r'[ \t]+.*[ \t]'+leaf+r'[ \t]*$', layout[0])
    args = re.findall(r'fs=btrfs argv\[([0-9]+)\]=<(.*)>$', receipt, re.M)
    if sorted(args) != [('1','-v'),('2','SPIKETEST'),('3','/dev/r'+leaf)]:
        raise ValueError('unexpected arguments or scratch partition')
    one(r'fs=btrfs refusing to format \(3 arguments\)$',receipt)
    return leaf, int(start), int(sectors)


if __name__ == '__main__':
    root = Path('erase-spike-out')
    result = check(*[(root/filename).read_text() for filename in
                     ('writer-guard.txt','btrfs.txt','formatter-argv.txt')])
    print('Matched %s at GPT start %d length %d sectors' % result)
