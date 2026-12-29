#!/usr/bin/env python
# platform: host-agnostic -- python 2.7 and 3
"""tests/SUITE, the list of every test: suite.py COMMAND ... (python 2.7 and 3)

  check [ROOT]      every test file has one line, every line has a file, every job named has a workflow job that keeps its
                    evidence (tests/lib/evidence.sh start JOB) and every such job a line, each test has a floor in tests/FLOORS for each of
                    its jobs, and publishing waits for the gate record. Prints what is wrong; exit 1 if any. Then, as "# " lines, what
                    a review should look at: the tests only a person runs, and those the last release had that are gone
  list JOB [ROOT]   the tests JOB runs, one a line
  record --root ROOT --evidence DIR --out FILE --sha SHA --shipyard V --macfuse PIN --needs FILE --attempts DIR [--tier TIER]...
         [--summary FILE] [--event EVENT] [--by WHO] [--override 'RUN[, RUN]...: REASON']
                    the gate record, from DIR/suite-evidence-JOB-aN: passed only when every test of the tiers (push) ran in each of
                    its jobs as often as tests/FLOORS says, with as many checks passed as it says and as the test planned, and nothing failed,
                    died, was skipped, left to do or tried again; and when no earlier run of this commit began a test and
                    did not pass; and every mutant of tests/mutants that does not wait for its fix
                    (tests/lib/mutants.py) turned its test red in its job. FILE of --needs is GitHub's toJSON(needs); DIR of --attempts is tests/lib/github-runs.py's.
                    --override, from a person's dispatch only, excuses the earlier runs it names, all of them, and nothing of this
                    run. Prints each refusal; exit 1
  verify --record FILE --sha SHA --shipyard V
                    exit 0 only for a passed record of this commit and shipyard
"""
from __future__ import print_function
import glob
import io
import json
import os
import re
import subprocess
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mutants

LAYERS = ('linux', 'linux-fuse', 'guest')
TIERS = ('push', 'gate')
# spec: tests/SUITE header -- what a test tried again it says in a line of ours, "# RETRIED NAME: ..."
RETRIED = re.compile(r'\s*# RETRIED ([\w-]+)')
NOT_OK = re.compile(r'.*\bnot ok\b(?!.*\s#\s*(?:todo|TODO|Todo)\b)')
BAIL = re.compile(r'.*Bail out!')
# platform: TAP -- a directive is a "#" after a space on a check's own line; and our tests' "# SKIP WHY" on a line of its own
SKIP = re.compile(r'\s*(?:(?:not )?ok\b.*\s#\s*(?:skip|SKIP|Skip)\b|# SKIP\b)')
TODO = re.compile(r'\s*(?:not )?ok\b.*\s#\s*(?:todo|TODO|Todo)\b')
PLAN = re.compile(r'1\.\.(\d+)\s*(?:#.*)?$')
# platform: how sh and bash say that a program they ran was killed: 10.9's with a number, Linux's with "(core dumped)" or alone after the pid
CRASH = re.compile(r'.*(?:\bSegmentation fault\b|\bAbort trap\b|\bBus error\b|\bIllegal instruction\b|\(core dumped\)|\b(?:Killed|Terminated): \d+|'
                   r'\bline \d+: +\d+ (?:Killed|Terminated|Aborted)\b)|(?:Aborted|Killed|Terminated)\s*$')
BEGAN = re.compile(r'suite: begin (.*\S)')
# platform: GitHub's last lines of a finished job's log, a cancelled one's too (tests/lib/github-runs.py)
WHOLE = re.compile(r'(?m)^(?:\S+Z )?Cleaning up orphan processes\s*$')
GATE = 'This commit has a gate record that passed'
MEASURE = '?'


def count(n, what, whats=None):
    return '%d %s' % (n, what if n == 1 else whats or what + 's')


def read(path):
    with io.open(path, encoding='utf-8', errors='replace') as f:
        return f.read()


class Suite(object):
    """entries: dicts of name, layer, tier, jobs (hand: why); allow: {retry's name: how many a run may have}; crash: {test: (how many
    programs may die in it, why)}; floors: {(test, job): (runs, checks passed, or None when nobody has measured it)}"""

    def __init__(self, root):
        self.entries, self.allow, self.crash, self.floors, self.wrong = [], {}, {}, {}, []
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
                elif not self.printed(root, 'RETRIED %s:' % words[1]):
                    self.wrong.append(at + '%s: no test prints "# RETRIED %s:"' % (words[1], words[1]))
                else:
                    self.allow[words[1]] = int(words[2])
                continue
            if words[0] == 'crash':
                if len(words) < 4 or not words[2].isdigit():
                    self.wrong.append(at + 'an allowed crash is "crash TEST NUMBER REASON", with a reason')
                else:
                    self.crash[words[1]] = (int(words[2]), ' '.join(words[3:]), at)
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
        for name in sorted(self.crash):
            if name not in seen:
                self.wrong.append(self.crash[name][2] + '%s: not in tests/SUITE' % name)
        self.read_floors(root)
        self.mutants, by_job = mutants.mutants(root), mutants.job_of(root)
        for m in self.mutants:
            if not m.waits:
                self.entries.append(dict(name='mutant:' + m.name, layer=m.layer, tier='push', jobs=by_job.get(m.name, []), why='',
                                         at='tests/mutants/%s: ' % m.name))
                self.floors.update((('mutant:' + m.name, j), (1, 1)) for j in by_job.get(m.name, []))

    def printed(self, root, words):
        return any(words in read(p) for p in glob.glob(os.path.join(root, 'tests', '*.sh')) + glob.glob(os.path.join(root, 'tests', 'lib', '*.sh')))

    def read_floors(self, root):
        path = os.path.join(root, 'tests', 'FLOORS')
        if not os.path.isfile(path):
            self.wrong.append('no tests/FLOORS in %s' % root)
            return
        want = set((e['name'], j) for e in self.entries for j in e['jobs'])
        for i, line in enumerate(read(path).split('\n'), 1):
            words = line.split()
            if not words or words[0].startswith('#'):
                continue
            at = 'tests/FLOORS:%d: ' % i
            if len(words) != 4 or not re.match(r'[1-9]\d*$', words[2]) or not re.match(r'[1-9]\d*$|\?$', words[3]):
                self.wrong.append(at + 'a floor is "TEST JOB RUNS CHECKS", each at least 1 (? for checks nobody has measured)')
                continue
            key = (words[0], words[1])
            if key in self.floors:
                self.wrong.append(at + '%s (%s): given twice' % key)
            elif key not in want:
                self.wrong.append(at + '%s (%s): not in tests/SUITE' % key)
            self.floors[key] = (int(words[2]), None if words[3] == MEASURE else int(words[3]))
        for key in sorted(want - set(self.floors)):
            self.wrong.append('%s (%s): no line in tests/FLOORS: how often it runs there, and how many checks pass' % key)

    def of(self, job):
        return [e['name'] for e in self.entries if job in e['jobs']]


def workflow_jobs(root):
    """{job as its evidence names it: workflow file}, a matrix expanded"""
    jobs = {}
    for path in sorted(glob.glob(os.path.join(root, '.github', 'workflows', '*.yml'))):
        for block in job_blocks(path).values():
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


def job_blocks(path):
    """{job: its lines of a workflow, comments left out}"""
    text = re.sub(r'(?m)^\s*#.*\n', '', read(path) + '\n')
    text = text[text.index('\njobs:') + 1:] if '\njobs:' in text else text if text.startswith('jobs:') else ''
    blocks = re.split(r'(?m)^  ([A-Za-z0-9_-]+):\s*$', text)
    return dict(zip(blocks[1::2], blocks[2::2]))


def key_of(block, key):
    """a job's KEY: its value, and any lines under it"""
    m = re.search(r'(?m)^    %s:(.*(?:\n(?:      .*|\s*$|    - .*))*)' % re.escape(key), block)
    return m.group(1) if m else ''


def wiring(root):
    """what makes the record matter: publish waits for it, and nothing else publishes or excuses an earlier run"""
    wrong, publishers = [], []
    files = dict((os.path.basename(p), p) for p in sorted(glob.glob(os.path.join(root, '.github', 'workflows', '*.y*ml'))))
    for name in sorted(files):
        for job, block in sorted(job_blocks(files[name]).items()):
            if re.search(r'publish-release\.yml|gh release (?:create|upload)', block):
                publishers.append((name, job))
        if name != 'release.yml' and 'gate_override' in read(files[name]):
            wrong.append('%s: names gate_override: only a person may excuse an earlier run' % name)
    if 'release.yml' not in files:
        return wrong + ['release.yml: no such workflow']
    jobs = job_blocks(files['release.yml'])
    if ('release.yml', 'publish') not in publishers:
        wrong.append('release.yml: publish does not call publish-release.yml')
    wrong += ['%s: %s publishes, and only publish in release.yml may' % p for p in publishers if p != ('release.yml', 'publish')]
    for j in ('gate-record', 'gate-check'):
        if not re.search(r'(?<![\w-])%s(?![\w-])' % j, key_of(jobs.get('publish', ''), 'needs')):
            wrong.append('release.yml: publish does not need %s' % j)
        if key_of(jobs.get(j, ''), 'continue-on-error'):
            wrong.append('release.yml: %s may fail and pass (continue-on-error)' % j)
    if re.search(r'\b(?:always|failure|cancelled|success)\s*\(', key_of(jobs.get('publish', ''), 'if')):
        wrong.append('release.yml: publish: its if: has a status function, so it can run though the gate failed')
    if key_of(jobs.get('gate-check', ''), 'name').strip() != GATE:
        wrong.append('release.yml: gate-check is not named "%s", by which later runs tell that this one passed' % GATE)
    if 'gate_override' in jobs.get('retry', ''):
        wrong.append('release.yml: retry names gate_override: only a person may excuse an earlier run')
    fields = [f for p in files.values() for f in re.findall(r'(?m)^\s*dispatch-field:\s*(.*?)\s*$', read(p))]
    if any(f != 'reconcile=true' for f in fields):
        wrong.append('reconcile.yml: dispatches with %s, not reconcile=true alone' % ', '.join(fields))
    return wrong


def notes(root):
    """what a review should look at, against the last release's tag"""
    s = Suite(root)
    hand = dict((e['name'], e['why']) for e in s.entries if e['layer'] == 'hand')

    def git(*a):
        try:
            p = subprocess.Popen(('git', '-C', root) + a, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            text = p.communicate()[0].decode('utf-8', 'replace')
        except OSError:
            return ''
        return '' if p.returncode else text
    tag = git('describe', '--tags', '--abbrev=0', '--match', '*-mavericks.*').strip()
    then = [f for f in git('ls-tree', '-r', '--name-only', tag, '--', 'tests/').split('\n') if re.match(r'tests/[^/]+\.(?:sh|bats)$', f)] if tag else []
    was = set(re.findall(r'(?m)^(\S+)\s+hand\s', git('show', '%s:tests/SUITE' % tag))) if tag else set()
    out = ['# only by hand%s: %s: %s' % (', new since ' + tag if n in then and n not in was else '', n, hand[n]) for n in sorted(hand)]
    out += ['# gone since %s: %s' % (tag, f) for f in then if not os.path.exists(os.path.join(root, f))]
    return out if tag else out + ['# no release tag here, so what the last release tested is not known']


def check(root):
    s = Suite(root)
    wrong = s.wrong
    if not os.path.isfile(os.path.join(root, 'tests', 'SUITE')):
        return wrong
    listed = dict((e['name'], e) for e in s.entries)
    wrong += wiring(root)
    wrong += mutants.check(root, listed)
    rel = lambda p: os.path.relpath(p, root)
    files = sorted(rel(p) for p in glob.glob(os.path.join(root, 'tests', '*'))
                   if os.path.isfile(p) and os.path.basename(p) not in ('SUITE', 'FLOORS'))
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
    sources = [read(p) for p in glob.glob(os.path.join(root, 'tests', '*.c'))]
    names = lambda text, f: re.search(r'(?<![\w.-])%s(?![\w-])' % re.escape(os.path.basename(f)), text)
    for f in files:
        if f not in tests and not any(names(t, f) for t in list(users.values()) + (sources if f.endswith('.h') else [])):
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
    """[{job, attempt, sha, shipyard, guest: {product: version} or None, runs: [{name, rc, secs, log}]}], first attempt first"""
    out = []
    # platform: actions/download-artifact@v8 -- the one artifact that matches a pattern is unpacked into the path itself (run 52070275264)
    for meta in glob.glob(os.path.join(top, 'meta')) + glob.glob(os.path.join(top, '*', 'meta')):
        j = dict(l.split('=', 1) for l in read(meta).split('\n') if '=' in l)
        j['attempt'] = int(j['attempt'])
        guest = first(os.path.join(os.path.dirname(meta), 'guest'))
        j['guest'] = guest and dict(l.split('=', 1) for l in guest.split('\n') if '=' in l)
        j['runs'] = [dict(name=read(p).strip(), rc=first(os.path.join(os.path.dirname(p), 'rc')),
                          secs=first(os.path.join(os.path.dirname(p), 'secs')), log=first(os.path.join(os.path.dirname(p), 'log')) or '')
                     for p in sorted(glob.glob(os.path.join(os.path.dirname(meta), 'tests', '*', 'name')))]
        out.append(j)
    return sorted(out, key=lambda j: (j['job'], j['attempt']))


def counts(run):
    lines = run['log'].split('\n')
    of = lambda pat: [l.strip() for l in lines if pat.match(l)]
    return dict(ok=[l for l in lines if re.match(r'ok\b', l) and not SKIP.match(l) and not TODO.match(l)],
                not_ok=[l.strip() for l in lines if NOT_OK.match(l) or BAIL.match(l)], skip=of(SKIP), todo=of(TODO), retried=of(RETRIED),
                crash=of(CRASH))


def unplanned(run):
    """what a run planned (each part's plan, added up) and made, when they differ"""
    lines = run['log'].split('\n')
    plans = [int(m.group(1)) for m in map(PLAN.match, lines) if m]
    made = len([l for l in lines if re.match(r'(?:not )?ok\b', l)])
    return 'planned %s and made %d' % (count(sum(plans), 'check'), made) if plans and sum(plans) != made else ''


def began(text):
    """(the test a job's log shows beginning, or '', or None; why None): None when the log is not there, or stops short of its end"""
    m = BEGAN.search(text or '')
    if m:
        return m.group(1), ''
    return ('', '') if text and WHOLE.search(text) else (None, 'its log is not whole' if text else 'its log cannot be read')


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
            test, why = began(first(os.path.join(attempts, log)))
            if test is None:
                refused.append("%s: tried again: attempt %d's log cannot be read whole, so what it had begun is not known" % (name, j['run_attempt']))
            elif test:
                refused.append('%s: tried again: attempt %d had begun %s' % (name, j['run_attempt'], test))
            out.append(dict(job=name, attempt=j['run_attempt'], log=log))
    return out


def earlier(attempts, excused, refused):
    """this commit's earlier runs, each refused unless it passed, began no test, or is excused; excused: a set of IDs"""
    try:
        r = json.loads(read(os.path.join(attempts, 'runs.json')))
        listed = 1 + r.get('later', 0) + len(r['runs'])
        if listed != r['total']:
            raise ValueError('%d in all, by GitHub, which listed %d' % (r['total'], listed))
    except (IOError, OSError, ValueError, KeyError, TypeError) as e:
        refused.append("this commit's runs cannot be read: %s" % e)
        return []
    out, bad = [], set()
    for run in sorted(r['runs'], key=lambda x: x['id']):
        d, say = os.path.join(attempts, 'run-%s' % run['id']), 'run %s of this commit (%s, %s)' % (run['id'], run['event'], run['head_branch'])
        test, why = '', ''
        if run['status'] != 'completed':
            refused.append(say + ' has not ended')
            why = 'not ended'
        elif run['conclusion'] != 'success':
            try:
                jobs = [j for j in json.loads(read(os.path.join(d, 'jobs.json'))) if j.get('conclusion') != 'skipped']
            except (IOError, OSError, ValueError):
                jobs, why = [], 'its jobs cannot be read'
            gate = sorted((j['run_attempt'], j['conclusion']) for j in jobs if j['name'] == GATE)
            if not (gate and gate[-1][1] == 'success'):
                found = [began(first(os.path.join(d, '%s.log' % j['id']))) for j in jobs if j.get('steps')]
                test = ([t for t, w in found if t] + [''])[0]
                why = why or ([w for t, w in found if t is None] + [''])[0]
            if test or why:
                bad.add(run['id'])
                if run['id'] not in excused:
                    refused.append(say + (' had begun %s and did not pass' % test if test else
                                          ' did not pass, and %s, so what it had begun is not known' % why))
        rec = dict(run=run['id'], event=run['event'], branch=run['head_branch'], conclusion=run['conclusion'], began=test)
        out.append(dict(rec, unknown=why) if why and not test else rec)
    for i in sorted(excused - bad):
        refused.append('gate_override: run %d is no earlier run of this commit that needs one' % i)
    return out


def override(o, refused):
    """what a person's dispatch said of the earlier runs: {runs, reason, by}, or None"""
    if not (o['override'] or '').strip():
        return None
    m = re.match(r'\s*(\d+(?:[\s,]+\d+)*)\s*:\s*(\S.*?)\s*$', o['override'], re.S)
    if not m:
        refused.append("gate_override: '%s' is not 'RUN[, RUN]...: REASON'" % o['override'])
    elif o['event'] != 'workflow_dispatch' or not o['by'] or o['by'].endswith('[bot]'):
        refused.append('gate_override: only a person who dispatches a run may give one, not %s (%s)' % (o['by'] or 'nobody', o['event']))
    else:
        return dict(runs=[int(x) for x in re.findall(r'\d+', m.group(1))], reason=re.sub(r'\s+', ' ', m.group(2)), by=o['by'])
    return None


def machines(attempts):
    """{job: what its log says of the mavericks-vm and the guest image it ran}"""
    out = {}
    try:
        jobs = json.loads(read(os.path.join(attempts, 'jobs.json')))
    except (IOError, OSError, ValueError):
        return out
    for j in jobs:
        text = first(os.path.join(attempts, '%s.log' % j['id'])) if 'mavericks-vm' in j['name'] else None
        if text:
            # platform: the runner's own line for the action it fetched, and mavericks-vm's for the guest it booted (job 160896367079)
            sha = re.search(r"Download action repository 'Mavergreen/mavericks-vm@\S+' \(SHA:([0-9a-f]+)\)", text)
            out[j['name']] = dict(mavericks_vm=sha and sha.group(1), guest=(re.findall(r'mavericks-vm: guest: (.*Mac OS X.*)', text) or [None])[0],
                                  host=(re.findall(r'mavericks-vm: host: (.*)', text) or [None])[0])
    return out


def summary(rec):
    """the record in a few lines, for the job's summary"""
    out = ['## Gate record: %s' % ('passed' if rec['passed'] else 'refused'), '', '%s of %s, shipyard %s' % (
        count(len(rec['tests']), 'test'), rec['sha'], rec['shipyard'])]
    if rec['override']:
        out += ['', 'Earlier runs %s of this commit were excused by %s: %s' % (', '.join(map(str, rec['override']['runs'])), rec['override']['by'], rec['override']['reason'])]
    out += ['', 'Guests had: ' + '; '.join('%s: %s' % (j, ', '.join('%s %s' % kv for kv in sorted((rec['guests'][j] or {}).items()))) for j in sorted(rec['guests']))]
    return '\n'.join(out + [''] + ['- ' + x for x in rec['refused']]) + '\n'


def write(path, text, mode='w'):
    with io.open(path, mode, encoding='utf-8') as f:
        f.write(text if isinstance(text, type(u'')) else text.decode('utf-8'))


def gate_test_job(tests):
    """A gate-tier claim needs a recorded gate test that actually checked something."""
    if not isinstance(tests, dict):
        return False
    for test in tests.values():
        if not isinstance(test, dict) or test.get('tier') != 'gate' or not isinstance(test.get('jobs'), dict):
            continue
        for job in test['jobs'].values():
            if (isinstance(job, dict) and type(job.get('ok')) is int and job['ok'] > 0 and
                    isinstance(job.get('exit'), list) and job['exit'] and
                    all(type(code) is int and code == 0 for code in job['exit']) and
                    all(type(job.get(key)) is int and job[key] == 0 for key in ('not_ok', 'skip', 'todo', 'retried'))):
                return True
    return False


def record(o):
    refused = check(o['root'])
    s = Suite(o['root'])
    listed = dict((e['name'], e) for e in s.entries)
    tiers = o['tier'] or ['push']
    last, tests, used, guests = {}, {}, {}, {}
    for j in evidence(o['evidence']):
        if j['job'] in last and last[j['job']]['runs']:
            was = last[j['job']]
            refused.append('%s: tried again: attempt %d had begun %s' % (j['job'], was['attempt'], was['runs'][0]['name']))
        last[j['job']] = j
    for job in sorted(last):
        j = last[job]
        if any(e['layer'] == 'guest' and job in e['jobs'] for e in s.entries):
            guests[job] = j['guest']
            if not j['guest'] or not j['guest'].get('macfuse'):
                refused.append('%s: nothing says what its guest had installed' % job)
            elif j['guest']['macfuse'] != o['macfuse']:
                refused.append('%s: its guest had macFUSE %s, not the pinned %s' % (job, j['guest']['macfuse'], o['macfuse']))
        for key, what in (('sha', 'commit'), ('shipyard', 'shipyard')):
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
            if unplanned(run):
                refused.append(say + unplanned(run))
            may = s.crash.get(name, (0, ''))
            if len(c['crash']) > may[0]:
                refused.append(say + '%s%s: %s' % (count(len(c['crash']), 'crash', 'crashes'), ', and tests/SUITE allows %d' % may[0] if may[0] else '', '; '.join(c['crash'])))
            more = []
            for l in c['retried']:
                kind = RETRIED.match(l).group(1)
                if kind in s.allow:
                    used.setdefault(kind, []).append(say[:-2])
                else:
                    more.append(l)
            if more:
                refused.append(say + '%d retried: %s' % (len(more), '; '.join(more)))
            t = tests.setdefault(name, dict(layer=e['layer'] if e else None, tier=e['tier'] if e else None, jobs={}))
            r = t['jobs'].setdefault(job, dict(attempt=j['attempt'], exit=[], seconds=0, ok=0, not_ok=0, skip=0, todo=0, retried=0, crash=0))
            r['exit'].append(None if run['rc'] is None else int(run['rc']))
            r['seconds'] += int(run['secs'] or 0)
            for key in c:
                r[key] += len(c[key])
    for e in s.entries:
        for job in e['jobs']:
            if e['tier'] in tiers and job not in tests.get(e['name'], dict(jobs={}))['jobs']:
                refused.append('%s (%s): did not run' % (e['name'], job))
    for name in sorted(tests):
        for job in sorted(tests[name]['jobs']):
            r, say = tests[name]['jobs'][job], '%s (%s): ' % (name, job)
            runs, floor = s.floors.get((name, job), (None, None))
            if runs is None:
                continue
            if len(r['exit']) != runs:
                refused.append(say + 'ran %s, and tests/FLOORS says %d' % (count(len(r['exit']), 'time'), runs))
            if floor is None:
                refused.append(say + 'tests/FLOORS has no measured floor for it; %s passed in this run' % count(r['ok'], 'check'))
            elif r['ok'] < floor:
                refused.append(say + '%s passed, and tests/FLOORS wants %d' % (count(r['ok'], 'check'), floor))
    for k in sorted(used):
        if len(used[k]) > s.allow[k]:
            refused.append('%s: %d in this run, tests/SUITE allows %d: %s' % (k, len(used[k]), s.allow[k], ', '.join(used[k])))
    needs = json.loads(read(o['needs']))
    for job in sorted(needs):
        if needs[job]['result'] != 'success':
            refused.append('%s: this job ended %s' % (job, needs[job]['result']))
    try:
        again = reruns(o['attempts'], refused)
    except (IOError, OSError, ValueError, KeyError) as e:
        again = []
        refused.append("this run's jobs cannot be read: %s" % e)
    saw = {}
    for m in s.mutants:
        logs = [r['log'] for j in last.values() for r in j['runs'] if r['name'] == 'mutant:' + m.name]
        line = [l for l in ''.join(logs[-1:]).split('\n') if l.startswith('ok - %s: ' % m.name)]
        if line:
            saw[m.name] = dict(test=m.test, check=m.check, rows=m.rows, seen=line[0].split(': ', 1)[1])
        elif logs and not m.waits:
            refused.append('mutant:%s: nothing shows %s went red' % (m.name, m.test))
    said = override(o, refused)
    before = earlier(o['attempts'], set(said['runs']) if said else set(), refused)
    if 'gate' in tiers and not gate_test_job(tests):
        refused.append('gate tier has no passing test job')
    rec = dict(schema=2, passed=not refused, sha=o['sha'], shipyard=o['shipyard'], macfuse=o['macfuse'], tiers=tiers, tests=tests, guests=guests, machines=machines(o['attempts']),
               earlier_runs=before, override=said, crashes_allowed=dict((k, dict(allowed=s.crash[k][0], why=s.crash[k][1])) for k in s.crash),
               allowed=dict((k, dict(allowed=s.allow[k], used=len(used.get(k, [])), by=used.get(k, []))) for k in s.allow),
               by_hand=dict((e['name'], e['why']) for e in s.entries if e['layer'] == 'hand'),
               mutants=saw, mutants_waiting=dict((m.name, m.waits) for m in s.mutants if m.waits), reruns=again, refused=refused)
    write(o['out'], json.dumps(rec, indent=1, sort_keys=True, separators=(',', ': ')))
    if o['summary']:
        write(o['summary'], summary(rec), 'a')
    return refused


def verify(o):
    if not os.path.isfile(o['record']):
        return ['no gate record at %s: nothing shows the suite ran for %s' % (o['record'], o['sha'])]
    try:
        r = json.loads(read(o['record']))
        wrong = ['the gate record %s %s, not %s' % (what, r[key], o[key]) for key, what in
                 (('sha', 'is for commit'), ('shipyard', 'was made with shipyard'), ('macfuse', 'was made with macFUSE')) if r[key] != o[key]]
        wrong += ['the gate record is missing %s tier' % tier for tier in o['tier'] if tier not in r['tiers']]
        if 'gate' in o['tier'] and not gate_test_job(r['tests']):
            wrong.append('gate tier has no passing test job')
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
        rc = out(check(argv[2] if len(argv) == 3 else '.'))
        out(notes(argv[2] if len(argv) == 3 else '.'))
        return rc
    if len(argv) >= 3 and argv[1] == 'list' and len(argv) <= 4:
        names = Suite(argv[3] if len(argv) == 4 else '.').of(argv[2])
        if not names:
            print('suite.py: tests/SUITE lists no test for job %s' % argv[2], file=sys.stderr)
            return 1
        print('\n'.join(names))
        return 0
    if len(argv) >= 2 and argv[1] == 'record':
        o = options(argv[2:], ['root', 'evidence', 'out', 'sha', 'shipyard', 'macfuse', 'needs', 'attempts'],
                    ['tier', 'summary', 'event', 'by', 'override'])
        if o:
            return out(record(o))
    if len(argv) >= 2 and argv[1] == 'verify':
        o = options(argv[2:], ['record', 'sha', 'shipyard', 'macfuse'], ['tier'])
        if o:
            return out(verify(o))
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
