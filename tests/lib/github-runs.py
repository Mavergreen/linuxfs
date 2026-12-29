#!/usr/bin/env python
# platform: host-agnostic -- python 2.7 and 3; needs gh, with a token that may read the repo's Actions
"""What GitHub knows of a run and of its commit's earlier runs, for tests/lib/suite.py record --attempts, which judges it.
usage: github-runs.py OWNER/REPO RUN_ID DIR

  DIR/jobs.json          every job of every attempt of the run; DIR/ID.log, the log of each that a later attempt ran again, or
                         that had a 10.9 guest
  DIR/runs.json          the commit's runs of the same workflow, on any branch and from any event, that came before this one, with
                         how many GitHub counts in all. One that has not ended is waited for, LINUXFS_RUNS_WAIT seconds at most (2700)
  DIR/run-ID/            the jobs and logs of an earlier run that did not pass, up to the first log in which a test begins
A file that could not be fetched whole is not there. Exits 0 all the same: what is missing is for the record to refuse.
"""
# platform: api.github.com -- a job an attempt carries over is listed again with a new id and its old started_at; one that ran again has a
#           new started_at (runs 51711932755 and 51709205947, 2026-12). A finished job's log ends with "Cleaning up orphan processes", then a
#           line for each: a cancelled job's too (job 160551363403)
from __future__ import print_function
import json
import os
import subprocess
import sys
import time

BEGIN = b'suite: begin '


def gh(path):
    """what GitHub answers, or None. platform: gh 2.96 refuses a log with terminal escape sequences unless told not to; one without that
    option refuses the option"""
    for wait in (0, 5, 20):
        time.sleep(wait if os.environ.get('LINUXFS_RUNS_WAIT') != '0' else 0)
        for more in ([['--allow-escape-sequences'], []] if path.endswith('/logs') else [[]]):
            p = subprocess.Popen(['gh', 'api'] + more + [path], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            text, err = p.communicate()
            if p.returncode == 0 and text:
                return text
    print('github-runs.py: %s: %s' % (path, err.decode('utf-8', 'replace').strip()), file=sys.stderr)
    return None


def pages(path, key):
    """(everything in the list, how many GitHub counts), or (None, 0)"""
    got, n = [], 1
    while True:
        text = gh('%s%sper_page=100&page=%d' % (path, '&' if '?' in path else '?', n))
        if text is None:
            return None, 0
        page = json.loads(text.decode('utf-8'))
        got += page[key]
        if not page[key] or len(got) >= page['total_count']:
            return got, page['total_count']
        n += 1


def save(path, data):
    with open(path + '.part', 'wb') as f:
        f.write(data if isinstance(data, bytes) else json.dumps(data, sort_keys=True).encode('utf-8'))
    os.rename(path + '.part', path)


def jobs(repo, run, to):
    if not os.path.isdir(to):
        os.makedirs(to)
    got, total = pages('repos/%s/actions/runs/%s/jobs?filter=all' % (repo, run), 'jobs')
    if got is None or len(got) < total:
        return []
    save(os.path.join(to, 'jobs.json'), got)
    return [j for j in got if j.get('conclusion') != 'skipped' and j.get('started_at') and j.get('steps')]


def log(repo, job, to):
    text = gh('repos/%s/actions/jobs/%s/logs' % (repo, job['id']))
    if text is not None:
        save(os.path.join(to, '%s.log' % job['id']), text)
    return text or b''


def main(repo, run, to):
    mine = jobs(repo, run, to)
    last = {}
    for j in mine:
        last[j['name']] = max(last.get(j['name'], ''), j['started_at'])
    seen = set()
    for j in mine:
        if (j['name'], j['started_at']) not in seen and (j['started_at'] != last[j['name']] or 'mavericks-vm' in j['name']):
            log(repo, j, to)
        seen.add((j['name'], j['started_at']))

    me = gh('repos/%s/actions/runs/%s' % (repo, run))
    if me is None:
        return
    me = json.loads(me.decode('utf-8'))
    end = time.time() + int(os.environ.get('LINUXFS_RUNS_WAIT', '2700'))
    while True:
        every, total = pages('repos/%s/actions/workflows/%s/runs?head_sha=%s' % (repo, me['workflow_id'], me['head_sha']), 'workflow_runs')
        if every is None:
            return
        old = [r for r in every if r['run_number'] < me['run_number']]
        running = [r['id'] for r in old if r['status'] != 'completed']
        if not running or time.time() >= end:
            break
        print('github-runs.py: waiting for this commit\'s earlier run %s to end' % running[0])
        sys.stdout.flush()
        time.sleep(60)
    save(os.path.join(to, 'runs.json'), dict(total=total, this=me['id'], later=len(every) - len(old) - 1,
         runs=[dict((k, r[k]) for k in ('id', 'event', 'head_branch', 'status', 'conclusion')) for r in old]))
    for r in old:
        if r['status'] == 'completed' and r['conclusion'] != 'success':
            d = os.path.join(to, 'run-%s' % r['id'])
            for j in jobs(repo, r['id'], d):
                if BEGIN in log(repo, j, d):
                    break


if __name__ == '__main__':
    if len(sys.argv) != 4:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    main(*sys.argv[1:])
