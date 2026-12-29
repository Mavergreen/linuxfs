#!/usr/bin/env python
# platform: host-agnostic -- python 2.7 and 3
"""tests/mutants, one fault a directory, and the test that must see it: mutants.py COMMAND ... (python 2.7 and 3)

  list JOB [ROOT]          the mutants JOB runs, one a line
  waiting [ROOT]           those whose fault's fix is not here yet, and what each waits for
  job JOB EV SCRATCH [N]   each of JOB's mutants through tests/lib/evidence.sh run EV mutant:NAME, N at a time (1); exit 1 if any failed
  one NAME SCRATCH         the mutant's test, on this tree and then on the mutant: exit 0 only when the named check passes on the
                           first and fails on the second
  built OUT [ROOT]         a build/build-formatters.sh build in OUT/NAME for each mutant whose fault is in a formatter or a checker, on Linux
  lkl NAME OUT             the mutant's kernel or lklfuse, built from OUT, a build-lkl-linux.sh build, which is put back after

A mutant NAME is tests/mutants/NAME/:
  expects      the test, then what the check's name has in it (then "says: TEXT" for a test that prints no "ok" lines: it must
               exit nonzero and print TEXT)
  layer        where the test runs, as in tests/SUITE
  tree.patch   the fault, in this repo's files (patch -p1), and/or
  lkl*.patch   the fault, in the patched LKL tree (patch -p1; tools/lkl alone for a guest's test), and/or
  drop         patches taken out of the LKL tree, one a line, by path, and/or
  env          the fault as VAR=VALUE lines; ${MUTANT} is this directory, and ${BUILT} is $LINUXFS_MUTANT_BUILT/NAME, which "built" made
  row          the rows of the test suite spec's list of past failures it puts back (none: a general one)
  waits        a path whose arrival makes the mutant one to run, then why; until then it is only listed
tests/mutants/JOBS says which job runs which tests' mutants: JOB TEST... , and "JOB K/N TEST" for the Kth of N shares.
A mutant's changed files carry the string LINUXFS_MUTANT, which tests/package-test.sh refuses in a package.
"""
from __future__ import print_function
import fcntl
import glob
import hashlib
import io
import os
import re
import shutil
import signal
import subprocess
import sys
import threading
import time
from multiprocessing.pool import ThreadPool

HERE = os.path.dirname(os.path.abspath(__file__))
MARK = 'LINUXFS_MUTANT'
FAULTS = ('tree.patch', 'env', 'drop')
FILES = FAULTS + ('expects', 'layer', 'row', 'waits')
LIMIT = int(os.environ.get('LINUXFS_MUTANT_LIMIT', '3600'))


def read(path):
    with io.open(path, encoding='utf-8', errors='replace') as f:
        return f.read()


def lines(path):
    return [l.strip() for l in read(path).split('\n') if l.strip()] if os.path.isfile(path) else []


class Mutant(object):
    def __init__(self, root, name):
        self.root, self.name, self.dir = root, name, os.path.join(root, 'tests', 'mutants', name)
        exp = lines(os.path.join(self.dir, 'expects'))
        self.test = exp[0] if exp else ''
        self.check = exp[1] if len(exp) > 1 else ''
        self.says = self.check[5:].strip() if self.check.startswith('says:') else ''
        self.layer = ''.join(lines(os.path.join(self.dir, 'layer')))
        self.rows = ' '.join(lines(os.path.join(self.dir, 'row'))).split()
        self.lkl = sorted(glob.glob(os.path.join(self.dir, 'lkl*.patch')))
        self.drop = lines(os.path.join(self.dir, 'drop'))
        self.tree = os.path.join(self.dir, 'tree.patch')
        w = lines(os.path.join(self.dir, 'waits'))
        self.waits = ' '.join(w[1:]) or w[0] if w and not os.path.exists(os.path.join(root, w[0])) else ''

    def env(self):
        out = {}
        for l in lines(os.path.join(self.dir, 'env')):
            k, v = l.split('=', 1)
            out[k] = v.replace('${MUTANT}', self.dir).replace('${BUILT}', os.path.join(os.environ.get('LINUXFS_MUTANT_BUILT', '/nonexistent'), self.name))
        return out

    def built(self):
        return any('${BUILT}' in l for l in lines(os.path.join(self.dir, 'env')))


def mutants(root):
    top = os.path.join(root, 'tests', 'mutants')
    return [Mutant(root, n) for n in sorted(os.listdir(top)) if os.path.isdir(os.path.join(top, n))] if os.path.isdir(top) else []


def jobs(root):
    """[(job, k, n, tests)]"""
    out = []
    for l in lines(os.path.join(root, 'tests', 'mutants', 'JOBS')):
        w = l.split()
        if w[0].startswith('#'):
            continue
        k, n = 1, 1
        if len(w) > 1 and re.match(r'\d+/\d+$', w[1]):
            k, n = [int(x) for x in w.pop(1).split('/')]
        out.append((w[0], k, n, w[1:]))
    return out


def job_of(root):
    """{mutant's name: [its job]}, of those to run"""
    out = {}
    every = [m for m in mutants(root) if not m.waits]
    for job, k, n, tests in jobs(root):
        mine = [m for m in every if m.test in tests]
        for m in mine[k - 1::n]:
            out.setdefault(m.name, []).append(job)
    return out


def check(root, listed):
    """what is wrong with tests/mutants; listed: {test: its tests/SUITE entry}"""
    wrong, by_job = [], job_of(root)
    for m in mutants(root):
        at = 'tests/mutants/%s: ' % m.name
        for f in os.listdir(m.dir):
            if f not in FILES and not re.match(r'lkl.*\.patch$', f) and not any(f in v for v in m.env().values()):
                wrong.append(at + '%s: not a file a mutant has' % f)
        if not (m.lkl or any(lines(os.path.join(m.dir, f)) for f in FAULTS)):
            wrong.append(at + 'holds no fault')
        if not m.check:
            wrong.append(at + 'expects names no test and check')
        if m.waits:
            continue
        e = listed.get(m.test)
        if not e:
            wrong.append(at + '%s: not a test in tests/SUITE' % m.test)
        elif e['layer'] != m.layer:
            wrong.append(at + 'layer %s, but tests/SUITE has %s for %s' % (m.layer or '(none)', e['layer'], m.test))
        if len(by_job.get(m.name, [])) != 1:
            wrong.append(at + '%s is in %d of the lines of tests/mutants/JOBS, not one' % (m.test, len(by_job.get(m.name, []))))
        for d in m.drop:
            if not os.path.isfile(os.path.join(root, d)):
                wrong.append(at + 'drops %s, which is not here' % d)
        if m.layer == 'guest':
            for f in sorted(set(f for p in m.lkl + [os.path.join(root, d) for d in m.drop if os.path.isfile(os.path.join(root, d))] for f in patched(p))):
                if not f.startswith('tools/lkl/'):
                    wrong.append(at + 'changes %s: a guest can compile again only tools/lkl' % f)
    return wrong


def run(argv, cwd=None):
    p = subprocess.Popen(argv, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    text = p.communicate()[0].decode('utf-8', 'replace')
    if p.returncode:
        raise SystemExit('%s: exit %d: %s' % (' '.join(argv), p.returncode, text.strip()[-1500:]))
    return text


def patched(diff):
    return [w[2:] for w in re.findall(r'(?m)^\+\+\+ (\S+)', read(diff))]


def mark(path, name):
    """leaves the mutant's mark in a file it changed, where a build keeps it"""
    if path.endswith(('.c', '.m')):
        add = '\n__attribute__((used)) static const char linuxfs_mutant[] = "%s %s";\n' % (MARK, name)
    elif path.endswith(('.h', '.patch', '.py', '.pl')):
        return
    else:
        add = '\n# %s %s\n' % (MARK, name)
    with io.open(path, 'a', encoding='utf-8') as f:
        f.write(add if isinstance(add, type(u'')) else add.decode('utf-8'))


def apply(diff, top, name, back=False):
    # platform: 10.9's patch(1) is GNU 2.5.8, which has no --no-backup-if-mismatch; -V never with -z keeps the .orig out of the way
    run(['patch', '-p1', '-s', '-f', '-d', top, '-i', diff] + (['-R'] if back else []))
    for f in patched(diff):
        p = os.path.join(top, f)
        if os.path.exists(p + '.orig'):
            os.remove(p + '.orig')
        if name and not back:
            mark(p, name)


def tree(m, to, fault):
    if os.path.isdir(to):
        shutil.rmtree(to)
    scratch = os.path.dirname(os.path.abspath(to))
    root = os.path.abspath(m.root)
    if scratch == root:
        raise SystemExit('mutant scratch cannot be the repository root')
    def ignore(d, names):
        skipped = ['.git', '.superpowers', '.claude'] if os.path.abspath(d) == root else []
        return skipped + [n for n in names if os.path.abspath(os.path.join(d, n)) == scratch]
    shutil.copytree(m.root, to, symlinks=True, ignore=ignore)
    if fault and os.path.isfile(m.tree):
        apply(m.tree, to, m.name)
    return to


def lkl(m, base):
    """the mutant's own build beside base's, kept by what it is made of; base's source is put back"""
    base = os.path.abspath(base)
    src = os.path.join(base, 'src')
    h = hashlib.sha256()
    for p in [os.path.join(m.root, d) for d in m.drop] + m.lkl + [os.path.join(m.root, 'build', 'build-lkl-linux.sh'), os.path.join(m.root, 'tests', 'lklfuse-ops-test.c')]:
        h.update(read(p).encode('utf-8'))
    h.update(read(os.path.join(base, 'patches.sum')).encode('utf-8') + read(os.path.join(base, 'pin')).encode('utf-8'))
    keep = os.path.join(os.environ.get('LINUXFS_MUTANT_KEEP') or os.path.join(os.path.dirname(base), 'mutants'), h.hexdigest()[:16])
    out = os.path.join(keep, 'out')
    if os.path.isfile(os.path.join(keep, 'done')):
        links(base, out)
        return out
    with open(os.path.join(base, 'mutant.lock'), 'w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        apfs = os.path.join(src, 'fs', 'apfs')
        todo = [(os.path.join(m.root, d), apfs if d.startswith('components/linux-apfs/') else src, True) for d in reversed(m.drop)] + [(p, src, False) for p in m.lkl]
        saved = {}
        for diff, top, _ in todo:
            for f in patched(diff):
                p = os.path.join(top, f)
                if os.path.isfile(p) and p not in saved:
                    with open(p, 'rb') as g:
                        saved[p] = g.read()
        try:
            for diff, top, back in todo:
                apply(diff, top, '', back)
            mark(os.path.join(src, 'tools', 'lkl', 'lklfuse.c'), m.name) if os.path.join(src, 'tools', 'lkl', 'lklfuse.c') in saved else None
            run(['sh', os.path.join(m.root, 'build', 'build-lkl-linux.sh'), base])
            if os.path.isdir(keep):
                shutil.rmtree(keep)
            os.makedirs(os.path.join(out, 'build'))
            shutil.copytree(os.path.join(base, 'tests'), os.path.join(out, 'tests'))
            for f in ('lklfuse', 'gate0-rw', 'pin', 'patches.sum', 'kernel.config'):
                shutil.copy2(os.path.join(base, f), os.path.join(out, f))
            shutil.copy2(os.path.join(base, 'liblkl.a'), os.path.join(out, 'build', 'liblkl.a'))
            links(base, out)
            open(os.path.join(keep, 'done'), 'w').close()
        finally:
            for p in saved:
                with open(p, 'wb') as g:
                    g.write(saved[p])
            for diff, top, _ in todo:
                for f in patched(diff):
                    p = os.path.join(top, f)
                    if p not in saved and os.path.exists(p):
                        os.remove(p)
            # The mutant build changes generated objects and headers as well as
            # executables. Rebuild a clean base from restored source before the
            # next unchanged check; this also runs after a failed mutant build.
            build = os.path.join(base, 'build')
            if os.path.isdir(build):
                shutil.rmtree(build)
            run(['sh', os.path.join(m.root, 'build', 'build-lkl-linux.sh'), base])
    return out


def mac(m, scratch):
    """a guest mutant's lklfuse and tests/lklfuse-ops, compiled again on the Mac that tests them (tests/lib/lklfuse-mutant-darwin.sh)"""
    built, tools = os.environ.get('GATE0_DARWIN_OUT'), os.environ.get('LINUXFS_LKL_TOOLS')
    if not built or not tools:
        raise SystemExit('mutants.py: %s changes lklfuse, and needs GATE0_DARWIN_OUT and LINUXFS_LKL_TOOLS' % m.name)
    top = os.path.join(scratch, m.name + '-lklfuse')
    shutil.rmtree(top, ignore_errors=True)
    shutil.copytree(tools, os.path.join(top, 'tools', 'lkl'), symlinks=True)
    for d in reversed(m.drop):
        apply(os.path.join(m.root, d), top, '', True)
    for p in m.lkl:
        apply(p, top, '')
    mark(os.path.join(top, 'tools', 'lkl', 'lklfuse.c'), m.name)
    out = os.path.join(top, 'out')
    run(['sh', os.path.join(m.root, 'tests', 'lib', 'lklfuse-mutant-darwin.sh'), built, os.path.join(top, 'tools', 'lkl'), out])
    return out


def links(base, out):
    for at, to in ((os.path.join(out, 'src'), os.path.join(base, 'src')), (os.path.join(out, 'build', 'include'), os.path.join(base, 'build', 'include')),
                   (os.path.join(out, 'liblkl.a'), os.path.join('build', 'liblkl.a'))):
        if os.path.lexists(at):
            os.remove(at)
        os.symlink(to, at)


def verdict(m, log):
    """(passed, failed): the lines of the named check"""
    if m.says:
        return [], [l for l in log if m.says in l]
    mine = [l for l in log if m.check in l]
    return [l for l in mine if re.match(r'ok\b', l) and not re.search(r'#\s*(skip|todo)\b', l, re.I)], [l for l in mine if re.match(r'not ok\b', l)]


def play(m, top, log, env, stop):
    """the mutant's test in top, its output in log; stop(line) ends it early. Its exit, or why it has none"""
    tmp = log + '.tmp'
    os.makedirs(tmp)
    e = dict(os.environ, TMPDIR=tmp, **env)
    ended = []
    with io.open(log, 'wb') as keep:
        p = subprocess.Popen(['sh', m.test], cwd=top, env=e, stdin=open(os.devnull), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, preexec_fn=os.setsid)

        def end(why):
            ended.append(why)
            try:
                os.killpg(p.pid, signal.SIGKILL)
            except OSError:
                pass
        clock = threading.Timer(LIMIT, end, ['still running after %d s' % LIMIT])
        clock.start()
        for raw in iter(p.stdout.readline, b''):
            keep.write(raw)
            if stop and stop(raw.decode('utf-8', 'replace')):
                end('')
                break
        p.stdout.close()
        rc = p.wait()
        clock.cancel()
    if m.layer != 'guest':
        shutil.rmtree(tmp, ignore_errors=True)
    return ended[0] if ended else rc


def one(root, name, scratch):
    m = Mutant(root, name)
    def say(ok, what):
        line = '%sok - %s: %s' % ('' if ok else 'not ', name, what.replace('#', ''))
        getattr(sys.stdout, 'buffer', sys.stdout).write(line.encode('utf-8') + b'\n')
        sys.stdout.flush()
        return 0 if ok else 1
    if m.waits:
        return say(False, 'waits for %s' % m.waits)
    base = os.environ.get('LINUXFS_MUTANT_LKL')
    on_mac = m.layer == 'guest'
    if (m.lkl or m.drop) and not base and not on_mac:
        return say(False, 'changes LKL, and LINUXFS_MUTANT_LKL names no build of it')
    kernel = lambda out: dict(LKLFUSE=os.path.join(out, 'lklfuse'), GATE0_WORK=os.path.dirname(out)) if not on_mac and (m.layer == 'linux-fuse' or m.lkl or m.drop) else {}
    if m.built() and not os.path.isdir(os.path.join(os.environ.get('LINUXFS_MUTANT_BUILT', ''), name)):
        return say(False, 'needs the programs "mutants.py built" makes, in LINUXFS_MUTANT_BUILT')
    scratch = os.path.abspath(scratch)
    logs = os.environ.get('LINUXFS_MUTANT_LOGS') or os.path.join(scratch, 'logs')
    for d in (scratch, logs):
        try:
            os.makedirs(d)
        except OSError:
            pass
    green = os.path.join(logs, 'unchanged-' + os.path.basename(m.test))
    with open(os.path.join(scratch, os.path.basename(m.test) + '.lock'), 'w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not os.path.isfile(green + '.exit'):
            top = tree(m, os.path.join(scratch, 'unchanged-' + os.path.basename(m.test)), False)
            shutil.rmtree(green + '.tmp', ignore_errors=True)
            rc = play(m, top, green, kernel(base) if base else {}, None)
            with open(green + '.exit', 'w') as f:
                f.write(str(rc))
            shutil.rmtree(top, ignore_errors=True)
    rc, log = read(green + '.exit'), read(green).split('\n')
    passed, failed = verdict(m, log)
    if failed or m.says and rc != '0':
        return say(False, '%s fails without the mutant: %s' % (m.test, (failed or [rc])[0]))
    if not m.says and not passed:
        return say(False, '%s has no passing check named "%s" without the mutant (exit %s)' % (m.test, m.check, rc))
    top = tree(m, os.path.join(scratch, name), True)
    env = m.env()
    if (m.lkl or m.drop) and on_mac:
        env = dict(env, GATE0_DARWIN_OUT=mac(m, scratch))
    elif m.lkl or m.drop:
        env = dict(kernel(lkl(m, base)), **env)
    elif base:
        env = dict(kernel(base), **env)
    red = os.path.join(logs, name)
    for p in (red, red + '.tmp'):
        shutil.rmtree(p, ignore_errors=True) if os.path.isdir(p) else os.path.exists(p) and os.remove(p)
    quick = m.layer == 'linux' and not m.says
    rc = play(m, top, red, env, (lambda l: m.check in l and l.startswith('not ok')) if quick else None)
    shutil.rmtree(top, ignore_errors=True)
    shutil.rmtree(os.path.join(scratch, name + '-lklfuse'), ignore_errors=True)
    passed, failed = verdict(m, read(red).split('\n'))
    if failed and (not m.says or rc != 0):
        return say(True, '%s sees it: %s' % (m.test, re.sub(r'\bnot ok\b', 'red', failed[0].strip())))
    if passed or m.says and rc == 0:
        return say(False, 'stayed green in %s: %s' % (m.test, (passed or ['it exited 0'])[0].strip()))
    tail = [l for l in read(red).split('\n') if l.strip()][-3:]
    return say(False, '%s ended (%s) without the check "%s": %s' % (m.test, rc, m.check, ' / '.join(tail)))


def job(root, name, ev, scratch, at_once):
    mine = sorted(m for m, js in job_of(root).items() if name in js)
    if not mine:
        print('mutants.py: tests/mutants/JOBS has no mutant for job %s' % name, file=sys.stderr)
        return 1
    said = threading.Lock()

    def go(m):
        t = time.time()
        p = subprocess.Popen(['sh', os.path.join(HERE, 'evidence.sh'), 'run', ev, 'mutant:' + m, sys.executable, os.path.abspath(__file__), 'one', m, scratch],
                             cwd=root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        text = p.communicate()[0]
        with said:
            getattr(sys.stdout, 'buffer', sys.stdout).write(text)
            print('mutant %s: %d s' % (m, time.time() - t))
            sys.stdout.flush()
        return p.returncode
    bad = [m for m, rc in zip(mine, ThreadPool(at_once).map(go, mine, 1)) if rc]
    print('mutants: %d of %d seen%s' % (len(mine) - len(bad), len(mine), ''.join('\n  not seen: ' + m for m in bad)))
    return 1 if bad else 0


def main(a):
    root = os.path.dirname(os.path.dirname(HERE))
    if len(a) in (3, 4) and a[1] == 'list':
        print('\n'.join(sorted(m for m, js in job_of(a[3] if len(a) == 4 else root).items() if a[2] in js)))
        return 0
    if len(a) in (2, 3) and a[1] == 'waiting':
        for m in mutants(a[2] if len(a) == 3 else root):
            if m.waits:
                print('%s: %s' % (m.name, m.waits))
        return 0
    if len(a) in (3, 4) and a[1] == 'built':
        for m in mutants(a[3] if len(a) == 4 else root):
            if m.built() and not m.waits:
                top = tree(m, os.path.join(os.path.abspath(a[2]), m.name + '-tree'), True)
                run(['sh', os.path.join(top, 'build', 'build-formatters.sh'), os.path.join(os.path.abspath(a[2]), m.name)], top)
                shutil.rmtree(top)
                print('built %s' % m.name)
        return 0
    if len(a) in (5, 6) and a[1] == 'job':
        return job(root, a[2], os.path.abspath(a[3]), os.path.abspath(a[4]), int(a[5]) if len(a) == 6 else 1)
    if len(a) == 4 and a[1] == 'one':
        return one(root, a[2], a[3])
    if len(a) == 4 and a[1] == 'lkl':
        print(lkl(Mutant(root, a[2]), a[3]))
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
