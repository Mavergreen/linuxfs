#!/usr/bin/env python
"""Two programs, one call each, on names they share, at the same moment. Does the kernel ever answer?

usage: names.py [--rounds N] [--busy] DIR CASE     prints what each was told; exit 3 when both stopped for 25 s (they are left as they are)
       names.py --cases                            the cases' names
"""
from __future__ import print_function
import errno, json, mmap, os, random, struct, subprocess, sys, tempfile, time

def touch(p):
    os.close(os.open(p, os.O_CREAT | os.O_WRONLY, 0o644))

def rd(p):
    os.close(os.open(p, os.O_RDONLY))

# CASE: (what is there before, program 0's call, program 1's call); a and b are folders, N the round's number
F = [('f', 'a/N')]
D = [('d', 'a/N')]
ln, rm, mv, md, rmd = os.link, os.unlink, os.rename, os.mkdir, os.rmdir
CASES = [
    ('link-unlink', F, (ln, 'a/N', 'a/N.l'), (rm, 'a/N')),
    ('linkout-unlink', F, (ln, 'a/N', 'b/N'), (rm, 'a/N')),
    ('link-rename', F, (ln, 'a/N', 'a/N.l'), (mv, 'a/N', 'a/N.r')),
    ('link-renameout', F, (ln, 'a/N', 'a/N.l'), (mv, 'a/N', 'b/N')),
    ('linkout-rename', F, (ln, 'a/N', 'b/N.l'), (mv, 'a/N', 'a/N.r')),
    ('linkout-renameout', F, (ln, 'a/N', 'b/N.l'), (mv, 'a/N', 'b/N')),
    ('link-link', F, (ln, 'a/N', 'a/N.1'), (ln, 'a/N', 'a/N.2')),
    ('link-linkout', F, (ln, 'a/N', 'a/N.1'), (ln, 'a/N', 'b/N.2')),
    ('link-stat', F, (ln, 'a/N', 'a/N.l'), (os.lstat, 'a/N')),
    ('link-open', F, (ln, 'a/N', 'a/N.l'), (rd, 'a/N')),
    ('link-list', F, (ln, 'a/N', 'a/N.l'), (os.listdir, 'a')),
    ('link-create', F, (ln, 'a/N', 'a/N.l'), (touch, 'a/N.c')),
    ('unlink-rename', F, (rm, 'a/N'), (mv, 'a/N', 'a/N.r')),
    ('unlink-renameout', F, (rm, 'a/N'), (mv, 'a/N', 'b/N')),
    ('rename-rename', F, (mv, 'a/N', 'a/N.1'), (mv, 'a/N', 'a/N.2')),
    ('renameout-rename', F, (mv, 'a/N', 'b/N'), (mv, 'a/N', 'a/N.2')),
    ('rename-both-ways', F + [('f', 'b/N.m')], (mv, 'a/N', 'b/N'), (mv, 'b/N.m', 'a/N.m')),
    ('rename-swapped', F + [('f', 'a/N.m')], (mv, 'a/N', 'a/N.m'), (mv, 'a/N.m', 'a/N')),
    ('rename-swapped-folders', F + [('f', 'b/N')], (mv, 'a/N', 'b/N'), (mv, 'b/N', 'a/N')),
    ('rename-over-unlink', F + [('f', 'a/N.m')], (mv, 'a/N.m', 'a/N'), (rm, 'a/N')),
    ('rmdir-create', D, (rmd, 'a/N'), (touch, 'a/N/x')),
    ('rmdir-mkdir', D, (rmd, 'a/N'), (md, 'a/N/x')),
    ('rmdir-renameinto', D + [('f', 'a/N.m')], (rmd, 'a/N'), (mv, 'a/N.m', 'a/N/x')),
    ('rmdir-linkinto', D + [('f', 'a/N.m')], (rmd, 'a/N'), (ln, 'a/N.m', 'a/N/x')),
    ('rmdir-rename', D, (rmd, 'a/N'), (mv, 'a/N', 'a/N.r')),
    ('rmdir-list', D, (rmd, 'a/N'), (os.listdir, 'a/N')),
    ('unlink-unlink', F, (rm, 'a/N'), (rm, 'a/N')),
]
SLOT = 16

def kid(top, case, me, rounds, meet):
    op = [c for c in CASES if c[0] == case][0][2 + me]
    m = mmap.mmap(os.open(meet, os.O_RDWR), 3 * SLOT)
    rng, said = random.Random(me), {}
    for i in range(rounds):
        struct.pack_into('q', m, me * SLOT, i + 1)
        while struct.unpack_from('q', m, (1 - me) * SLOT)[0] < i + 1:
            pass
        for _ in range(rng.randrange(400) if rng.random() < 0.8 else 0):
            pass
        try:
            op[0](*[os.path.join(top, p.replace('N', 'n%d' % i)) for p in op[1:]])
            k = 'ok'
        except EnvironmentError as e:
            k = errno.errorcode.get(e.errno, str(e.errno))
        said[k] = said.get(k, 0) + 1
    struct.pack_into('q', m, me * SLOT, 1 << 40)
    with open('%s.%d' % (meet, me), 'w') as f:
        f.write(json.dumps(said, sort_keys=True))

def busy(top, meet):
    m, i = mmap.mmap(os.open(meet, os.O_RDWR), 3 * SLOT), 0
    while not struct.unpack_from('q', m, 2 * SLOT)[0]:
        i += 1
        os.path.lexists(os.path.join(top, 'a', 'missing%d' % i))

def main(v):
    if v[0] == '--cases':
        print('\n'.join(c[0] for c in CASES)); return 0
    if v[0] == '--kid':
        kid(v[1], v[2], int(v[3]), int(v[4]), v[5]); return 0
    if v[0] == '--busybody':
        busy(v[1], v[2]); return 0
    if os.environ.get('LINUXFS_DISPOSABLE_GUEST') != '1':
        print('only in a throwaway guest'); return 77
    rounds, third = 1500, False
    while v[0].startswith('--'):
        o = v.pop(0)
        if o == '--rounds': rounds = int(v.pop(0))
        if o == '--busy': third = True
    top, case = v
    for d in 'ab':
        os.mkdir(os.path.join(top, d))
    for i in range(rounds):
        for kind, p in [c for c in CASES if c[0] == case][0][1]:
            p = os.path.join(top, p.replace('N', 'n%d' % i))
            if kind == 'd': os.mkdir(p)
            else: touch(p)
    fd, meet = tempfile.mkstemp()
    os.write(fd, b'\0' * 3 * SLOT)
    m, null = mmap.mmap(fd, 3 * SLOT), open(os.devnull, 'r+')
    err = open(meet + '.err', 'w')
    def start(*a):
        return subprocess.Popen([sys.executable, '-B', os.path.abspath(__file__)] + [str(x) for x in a], stdin=null, stdout=null, stderr=err, close_fds=True)
    kids = [start('--kid', top, case, n, rounds, meet) for n in (0, 1)]
    extra = [start('--busybody', top, meet)] if third else []
    t0 = last = time.time(); seen = None
    while any(k.poll() is None for k in kids):
        now = [struct.unpack_from('q', m, n * SLOT)[0] for n in (0, 1)]
        if now != seen: seen, last = now, time.time()
        if time.time() - last > 25:
            print('%-24s HUNG in round %d of %d after %.0f s; pids %s' % (case, min(now), rounds, last - t0, ' '.join(str(k.pid) for k in kids + extra)))
            return 3
        if any(k.poll() for k in kids):
            print('%-24s a program died: %s' % (case, open(meet + '.err').read())); return 2
        time.sleep(0.05)
    struct.pack_into('q', m, 2 * SLOT, 1)
    print('%-24s answered %d rounds in %.0f s: %s | %s' % (case, rounds, time.time() - t0, open(meet + '.0').read(), open(meet + '.1').read()))
    return 0

if __name__ == '__main__':
    r = main(sys.argv[1:])
    sys.stdout.flush()
    os._exit(r)
