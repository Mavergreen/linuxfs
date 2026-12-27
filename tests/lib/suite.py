#!/usr/bin/env python
# platform: host-agnostic -- python 2.7 and 3
"""tests/SUITE, the list of every test: suite.py COMMAND ... (python 2.7 and 3)

  check [ROOT]      every test file has one line, every line has a file, every job named has a workflow job that keeps its
                    evidence (tests/lib/evidence.sh start JOB) and every such job a line. Prints what is wrong; exit 1 if any
  list JOB [ROOT]   the tests JOB runs, one a line
  record --root ROOT --evidence DIR --out FILE --sha SHA --shipyard V --macfuse V [--tier TIER]... [--needs FILE] [--attempts DIR]
                    the gate record, from DIR/suite-evidence-JOB-aN: passed only when every test of the tiers (push) ran in each of
                    its jobs with nothing failed, skipped, left to do or tried again, and every mutant of tests/mutants that does
                    not wait for its fix (tests/lib/mutants.py) turned its test red in its job. FILE of --needs is GitHub's toJSON(needs);
                    DIR of --attempts has jobs.json, every job of every attempt of the run, and ID.log. Prints each refusal; exit 1
  verify --record FILE --sha SHA --shipyard V --macfuse V
                    exit 0 only for a passed record of this commit, shipyard and macFUSE
"""
from __future__ import print_function
import glob
import io
import json
import os
import re
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mutants

LAYERS = ('linux', 'linux-fuse', 'guest')
TIERS = ('push', 'gate')
# a line saying something was tried again, whatever it was; and those an "allow" line of tests/SUITE can name
RETRIED = re.compile(r'\s*#.*?(\bretrying\b|\bbusy; retry \d|\bunmount_clean: attempt \d+ of \d+ .*refused)')
RETRIES = {'attach-stall': re.compile(r'\s*# retrying hdiutil attach: .*no mountable file systems')}
NOT_OK = re.compile(r'not ok\b(?!.*#\s*todo\b)', re.I)
SKIP = re.compile(r'.*#\s*skip\b', re.I)
TODO = re.compile(r'.*#\s*todo\b', re.I)
BEGAN = re.compile(r'(?m)^(?:\d{4}-\S+Z )?suite: begin (\S+)')


def read(path):
    with io.open(path, encoding='utf-8', errors='replace') as f:
        return f.read()


class Suite(object):
    """entries: dicts of name, layer, tier, jobs (hand: why); allow: {retry's name: how many a run may have}"""

    def __init__(self, root):
        self.entries, self.allow, self.wrong = [], {}, []
        path = os.path.join(root, 'tests', 'SUITE')
        if not os.path.isfile(path):
            self.wrong.append('no tests/SUITE in %s' % root)
            return
        seen = set()
        for i, line in enumerate(read(path).split('\n'), 1):
            words = line.split()
            if not words or words[0].startswith('#'):
                continue
            at = 'tests/SUITE:%d: ' % i
            if words[0] == 'allow':
                if len(words) != 3 or not words[2].isdigit():
                    self.wrong.append(at + 'an allowance is "allow NAME NUMBER"')
                elif words[1] not in RETRIES:
                    self.wrong.append(at + '%s: no such retry (%s)' % (words[1], ', '.join(sorted(RETRIES))))
                else:
                    self.allow[words[1]] = int(words[2])
                continue
            name = words[0]
            if name in seen:
                self.wrong.append(at + '%s: listed twice' % name)
                continue
            seen.add(name)
            e = dict(name=name, layer=words[1] if len(words) > 1 else '', tier='', jobs=[], why='', at=at)
            if e['layer'] == 'hand':
                e['why'] = ' '.join(words[2:])
                if not e['why']:
                    self.wrong.append(at + '%s: a test run by hand needs its reason' % name)
            elif e['layer'] not in LAYERS:
                self.wrong.append(at + '%s: %s: no such layer (%s, hand)' % (name, e['layer'], ', '.join(LAYERS)))
            else:
                e['tier'] = words[2] if len(words) > 2 else ''
                e['jobs'] = words[3:]
                if e['tier'] not in TIERS:
                    self.wrong.append(at + '%s: %s: no such tier (%s)' % (name, e['tier'], ', '.join(TIERS)))
                if not e['jobs']:
                    self.wrong.append(at + '%s: names no job' % name)
            self.entries.append(e)
        self.mutants, by_job = mutants.mutants(root), mutants.job_of(root)
        for m in self.mutants:
            if not m.waits:
                self.entries.append(dict(name='mutant:' + m.name, layer=m.layer, tier='push', jobs=by_job.get(m.name, []), why='',
                                         at='tests/mutants/%s: ' % m.name))

    def of(self, job):
        return [e['name'] for e in self.entries if job in e['jobs']]


def workflow_jobs(root):
    """{job as its evidence names it: workflow file}, a matrix expanded"""
    jobs = {}
    for path in sorted(glob.glob(os.path.join(root, '.github', 'workflows', '*.yml'))):
        for block in re.split(r'(?m)^(?=  [A-Za-z0-9_-]+:\s*$)', read(path)):
            matrix = re.search(r'(?m)^( *)matrix:\n((?:\1 +.*\n)+)', block)
            for m in re.finditer(r'evidence\.sh start (?:"([^"\n]*)"|(\S+))', block):
                names = [m.group(1) or m.group(2)]
                for key in re.findall(r'\$\{\{ *matrix\.(\w+) *\}\}', names[0]):
                    vals = []
                    for lst, one in re.findall(r'\b%s: *(?:\[([^\]]*)\]|([\w.-]+))' % key, matrix.group(2) if matrix else ''):
                        vals += [v.strip() for v in lst.split(',')] if lst else [one]
                    names = [re.sub(r'\$\{\{ *matrix\.%s *\}\}' % key, v, x) for x in names for v in vals]
                for x in names:
                    jobs[x] = os.path.basename(path)
    return jobs


def workflow_steps(root):
    """{step:NAME: workflow file}, of the steps that run through evidence.sh"""
    return dict((name, os.path.basename(p)) for p in sorted(glob.glob(os.path.join(root, '.github', 'workflows', '*.yml')))
                for name in re.findall(r'evidence\.sh run \S+ (step:[\w-]+)', read(p)))


def host_of(path):
    m = re.search(r'(?m)^# platform: (host-agnostic|macOS-only)', read(path))
    return m.group(1) if m else ''


def check(root):
    s = Suite(root)
    wrong = s.wrong
    if not os.path.isfile(os.path.join(root, 'tests', 'SUITE')):
        return wrong
    listed = dict((e['name'], e) for e in s.entries)
    wrong += mutants.check(root, listed)
    rel = lambda p: os.path.relpath(p, root)
    files = sorted(rel(p) for p in glob.glob(os.path.join(root, 'tests', '*'))
                   if os.path.isfile(p) and os.path.basename(p) != 'SUITE')
    tests = [f for f in files if f.endswith(('.sh', '.bats'))]
    for f in tests:
        if f not in listed:
            wrong.append('%s: not in tests/SUITE: say where it runs, or why only by hand' % f)
    jobs, steps = workflow_jobs(root), workflow_steps(root)
    for name in sorted(steps):
        if name not in listed:
            wrong.append('%s: a step in %s, not in tests/SUITE' % (name, steps[name]))
    for e in s.entries:
        name, at = e['name'], e['at']
        if name.startswith('mutant:'):
            pass
        elif name.startswith('step:'):
            if name not in steps:
                wrong.append(at + '%s: no workflow has this step (tests/lib/evidence.sh run DIR %s)' % (name, name))
        else:
            path = os.path.join(root, name)
            if not os.path.isfile(path):
                wrong.append(at + '%s: no such file' % name)
                continue
            host = host_of(path) if name in tests else ''
            if e['layer'] in ('linux', 'linux-fuse') and host == 'macOS-only':
                wrong.append(at + '%s: macOS-only, by its header, yet listed for Linux' % name)
        for j in e['jobs']:
            if j not in jobs:
                wrong.append(at + '%s: %s: no workflow has this job (tests/lib/evidence.sh start %s)' % (name, j, j))
    used = set(j for e in s.entries for j in e['jobs'])
    for j in sorted(jobs):
        if j not in used:
            wrong.append('%s: a job in %s that keeps evidence, with no line in tests/SUITE' % (j, jobs[j]))

    build = glob.glob(os.path.join(root, 'build', '*.sh'))
    users = dict((rel(p), read(p)) for p in build + [os.path.join(root, f) for f in tests if f in listed])
    for f in [p for top in ('tools', 'components') for p in glob.glob(os.path.join(root, top, '*.[chm]')) + glob.glob(os.path.join(root, top, '*', 'src', '*.[ch]'))]:
        users[rel(f)] = read(f)
    names = lambda text, f: re.search(r'(?<![\w.-])%s(?![\w-])' % re.escape(os.path.basename(f)), text)
    for f in files:
        if f not in tests and not any(names(t, f) for t in users.values()):
            wrong.append('%s: no listed test or build script names it' % f)
    helpers = sorted(rel(p) for p in glob.glob(os.path.join(root, 'tests', 'lib', '*')) if os.path.isfile(p) and not p.endswith('.pyc'))
    for p in helpers + [rel(p) for p in glob.glob(os.path.join(root, '.github', 'workflows', '*.yml'))]:
        users[p] = read(os.path.join(root, p))
    for f in helpers:
        if not any(names(t, f) for p, t in users.items() if p != f):
            wrong.append('%s: nothing uses it' % f)
    return wrong


def first(path):
    try:
        return read(path).strip()
    except (IOError, OSError):
        return None


def evidence(top):
    """[{job, attempt, sha, shipyard, macfuse, runs: [{name, rc, secs, log}]}], first attempt first"""
    out = []
    for meta in glob.glob(os.path.join(top, '*', 'meta')):
        j = dict(l.split('=', 1) for l in read(meta).split('\n') if '=' in l)
        j['attempt'] = int(j['attempt'])
        j['runs'] = [dict(name=read(p).strip(), rc=first(os.path.join(os.path.dirname(p), 'rc')),
                          secs=first(os.path.join(os.path.dirname(p), 'secs')), log=first(os.path.join(os.path.dirname(p), 'log')) or '')
                     for p in sorted(glob.glob(os.path.join(os.path.dirname(meta), 'tests', '*', 'name')))]
        out.append(j)
    return sorted(out, key=lambda j: (j['job'], j['attempt']))


def counts(run):
    lines = run['log'].split('\n')
    of = lambda pat: [l.strip() for l in lines if pat.match(l)]
    return dict(ok=[l for l in lines if re.match(r'ok\b', l) and not SKIP.match(l) and not TODO.match(l)],
                not_ok=of(NOT_OK), skip=of(SKIP), todo=of(TODO), retried=of(RETRIED))


def died(run):
    own = r'(?:%s|(?:[^:]*/)?tests/lib/[^:/]*): line \d+: .*: (?:unbound variable|parameter null or not set|bad substitution)$'
    m = re.search(r'(?m)^' + own % re.escape(run['name']), run['log'])
    return m.group(0) if m else ''


def reruns(attempts, refused):
    """what GitHub ran more than once: a job carried over into a later attempt has another id but its old started_at"""
    out, by = [], {}
    for j in json.loads(read(os.path.join(attempts, 'jobs.json'))):
        if j.get('conclusion') != 'skipped' and j.get('started_at'):
            by.setdefault(j['name'], {}).setdefault(j['started_at'], j)
    for name in sorted(by):
        for at in sorted(by[name])[:-1]:
            j = by[name][at]
            if not j.get('steps'):
                continue
            log = '%s.log' % j['id']
            text = first(os.path.join(attempts, log))
            began = BEGAN.search(text) if text else None
            if not text:
                refused.append("%s: tried again: attempt %d's log cannot be read, so what it had begun is not known" % (name, j['run_attempt']))
            elif began:
                refused.append('%s: tried again: attempt %d had begun %s' % (name, j['run_attempt'], began.group(1)))
            out.append(dict(job=name, attempt=j['run_attempt'], log=log))
    return out


def record(o):
    refused = check(o['root'])
    s = Suite(o['root'])
    listed = dict((e['name'], e) for e in s.entries)
    tiers = o['tier'] or ['push']
    last, tests, used = {}, {}, {}
    for j in evidence(o['evidence']):
        if j['job'] in last and last[j['job']]['runs']:
            was = last[j['job']]
            refused.append('%s: tried again: attempt %d had begun %s' % (j['job'], was['attempt'], was['runs'][0]['name']))
        last[j['job']] = j
    for job in sorted(last):
        j = last[job]
        for key, what in (('sha', 'commit'), ('shipyard', 'shipyard'), ('macfuse', 'macFUSE')):
            if j.get(key) != o[key]:
                refused.append('%s: its evidence is for %s %s, not %s' % (job, what, j.get(key) or '(none)', o[key]))
        for run in j['runs']:
            name, say = run['name'], '%s (%s): ' % (run['name'], job)
            e = listed.get(name)
            if not e:
                refused.append(say + 'ran, but is not in tests/SUITE')
            elif job not in e['jobs']:
                refused.append(say + 'ran, but tests/SUITE has it not listed for this job')
            c = counts(run)
            if run['rc'] is None:
                refused.append(say + 'never ended')
            elif run['rc'] != '0':
                refused.append(say + 'exit %s%s' % (run['rc'], ', a skip' if run['rc'] == '77' else ''))
            if not run['log']:
                refused.append(say + 'said nothing, so nothing shows it checked anything')
            if died(run):
                refused.append(say + 'its shell died: ' + died(run))
            for key, what in (('not_ok', 'not ok'), ('skip', 'skip'), ('todo', 'todo')):
                if c[key]:
                    refused.append(say + '%d %s: %s' % (len(c[key]), what, '; '.join(c[key])))
            more = []
            for l in c['retried']:
                kind = [k for k in sorted(RETRIES) if k in s.allow and RETRIES[k].match(l)]
                if kind:
                    used.setdefault(kind[0], []).append(say[:-2])
                else:
                    more.append(l)
            if more:
                refused.append(say + '%d retried: %s' % (len(more), '; '.join(more)))
            t = tests.setdefault(name, dict(layer=e['layer'] if e else None, tier=e['tier'] if e else None, jobs={}))
            r = t['jobs'].setdefault(job, dict(attempt=j['attempt'], exit=[], seconds=0, ok=0, not_ok=0, skip=0, todo=0, retried=0))
            r['exit'].append(None if run['rc'] is None else int(run['rc']))
            r['seconds'] += int(run['secs'] or 0)
            for key in c:
                r[key] += len(c[key])
    for e in s.entries:
        for job in e['jobs']:
            if e['tier'] in tiers and job not in tests.get(e['name'], dict(jobs={}))['jobs']:
                refused.append('%s (%s): did not run' % (e['name'], job))
    for k in sorted(used):
        if len(used[k]) > s.allow[k]:
            refused.append('%s: %d in this run, tests/SUITE allows %d: %s' % (k, len(used[k]), s.allow[k], ', '.join(used[k])))
    needs = json.loads(read(o['needs'])) if o['needs'] else {}
    for job in sorted(needs):
        if needs[job]['result'] != 'success':
            refused.append('%s: this job ended %s' % (job, needs[job]['result']))
    again = reruns(o['attempts'], refused) if o['attempts'] else []
    saw = {}
    for m in s.mutants:
        logs = [r['log'] for j in last.values() for r in j['runs'] if r['name'] == 'mutant:' + m.name]
        line = [l for l in ''.join(logs[-1:]).split('\n') if l.startswith('ok - %s: ' % m.name)]
        if line:
            saw[m.name] = dict(test=m.test, check=m.check, rows=m.rows, seen=line[0].split(': ', 1)[1])
        elif logs and not m.waits:
            refused.append('mutant:%s: nothing shows %s went red' % (m.name, m.test))
    rec = dict(schema=1, passed=not refused, sha=o['sha'], shipyard=o['shipyard'], macfuse=o['macfuse'], tiers=tiers, tests=tests,
               allowed=dict((k, dict(allowed=s.allow[k], used=len(used.get(k, [])), by=used.get(k, []))) for k in s.allow),
               by_hand=dict((e['name'], e['why']) for e in s.entries if e['layer'] == 'hand'),
               mutants=saw, mutants_waiting=dict((m.name, m.waits) for m in s.mutants if m.waits), reruns=again, refused=refused)
    with io.open(o['out'], 'w', encoding='utf-8') as f:
        text = json.dumps(rec, indent=1, sort_keys=True, separators=(',', ': '))
        f.write(text if isinstance(text, type(u'')) else text.decode('utf-8'))
    return refused


def verify(o):
    if not os.path.isfile(o['record']):
        return ['no gate record at %s: nothing shows the suite ran for %s' % (o['record'], o['sha'])]
    try:
        r = json.loads(read(o['record']))
        wrong = ['the gate record %s %s, not %s' % (what, r[key], o[key]) for key, what in
                 (('sha', 'is for commit'), ('shipyard', 'was made with shipyard'), ('macfuse', 'was made with macFUSE')) if r[key] != o[key]]
        if r['passed'] is not True or r['refused']:
            wrong += ['the gate record refuses this commit:'] + ['  ' + x for x in r['refused']]
        return wrong
    except (ValueError, KeyError, TypeError) as e:
        return ['cannot read the gate record %s: %r' % (o['record'], e)]


def options(args, need, may):
    o = dict((k, None) for k in need + may)
    o['tier'] = []
    if len(args) % 2:
        return None
    for k, v in zip(args[::2], args[1::2]):
        k = k[2:] if k.startswith('--') else ''
        if k == 'tier' and k in may and v in TIERS:
            o['tier'].append(v)
        elif k in o and k != 'tier':
            o[k] = v
        else:
            return None
    return o if all(o[k] for k in need) else None


def out(lines, to=sys.stdout):
    for l in lines:
        l = l + u'\n'
        to.write(l if isinstance(l, str) else l.encode('utf-8'))
    return 1 if lines else 0


def main(argv):
    if len(argv) >= 2 and argv[1] == 'check' and len(argv) <= 3:
        return out(check(argv[2] if len(argv) == 3 else '.'))
    if len(argv) >= 3 and argv[1] == 'list' and len(argv) <= 4:
        names = Suite(argv[3] if len(argv) == 4 else '.').of(argv[2])
        if not names:
            print('suite.py: tests/SUITE lists no test for job %s' % argv[2], file=sys.stderr)
            return 1
        print('\n'.join(names))
        return 0
    if len(argv) >= 2 and argv[1] == 'record':
        o = options(argv[2:], ['root', 'evidence', 'out', 'sha', 'shipyard', 'macfuse'], ['tier', 'needs', 'attempts'])
        if o:
            return out(record(o))
    if len(argv) >= 2 and argv[1] == 'verify':
        o = options(argv[2:], ['record', 'sha', 'shipyard', 'macfuse'], [])
        if o:
            return out(verify(o))
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
