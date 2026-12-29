#!/bin/sh
# platform: host-agnostic -- synthetic exact-SHA GitHub API provenance only
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
python3 -B - "$ROOT/tests/lib/gate-push-evidence.py" "$ROOT/.github/workflows/gate.yml" <<'PY'
import copy
import datetime
import importlib.util
import pathlib
import sys

spec = importlib.util.spec_from_file_location('push_evidence', sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
sha = 'a' * 40
repo = 1467830398
run_id = 52084871488
now = datetime.datetime(2026, 12, 29, 12, tzinfo=datetime.timezone.utc)
jobs = ['build', 'smoke']
run = {'id': run_id, 'path': '.github/workflows/release.yml', 'head_sha': sha,
       'event': 'push', 'status': 'completed', 'conclusion': 'success',
       'run_attempt': 1, 'repository': {'id': repo}, 'head_repository': {'id': repo}}

def artifact(job, identifier):
    return {'id': identifier, 'name': 'suite-evidence-%s-a1' % job,
            'expired': False, 'expires_at': '2027-03-27T08:59:46Z',
            'size_in_bytes': 7204, 'digest': 'sha256:' + 'b' * 64,
            'archive_download_url': 'https://api.github.com/repos/Mavergreen/linuxfs/actions/artifacts/%d/zip' % identifier,
            'workflow_run': {'id': run_id, 'head_sha': sha,
                             'repository_id': repo, 'head_repository_id': repo}}

runs = {'total_count': 1, 'workflow_runs': [run]}
artifacts = {'total_count': 2, 'artifacts': [artifact('build', 1001), artifact('smoke', 1002)]}
count = 0

def changed(obj, *keys, value):
    obj = copy.deepcopy(obj)
    item = obj
    for key in keys[:-1]:
        item = item[key]
    item[keys[-1]] = value
    return obj

def selected(rs=runs, ar=artifacts, candidate=sha, required=jobs, repository=repo):
    return module.select(rs, ar, candidate, repository, required, now)

def ok(label, rs=runs, ar=artifacts, **kwargs):
    global count
    count += 1
    result = selected(rs, ar, **kwargs)
    assert result == {'run_id': run_id, 'artifact_ids': [1001, 1002],
                      'sha': sha, 'jobs': jobs}, result
    print('ok %d - %s' % (count, label))

def red(label, rs=runs, ar=artifacts, **kwargs):
    global count
    count += 1
    try:
        selected(rs, ar, **kwargs)
    except ValueError:
        print('ok %d - rejects %s' % (count, label))
    else:
        print('not ok %d - accepts %s' % (count, label))
        raise AssertionError(label)

ok('one completed successful release push at exact SHA with both jobs')
red('short candidate SHA', candidate='abc')
red('different candidate SHA', candidate='c' * 40)
red('partial runs page', rs=changed(runs, 'total_count', value=2))
red('earlier failed run at the same SHA',
    rs={'total_count': 2, 'workflow_runs': [dict(run, id=run_id - 1, conclusion='failure'), run]})
red('another dispatch at the same SHA',
    rs={'total_count': 2, 'workflow_runs': [dict(run, id=run_id - 1, event='workflow_dispatch'), run]})
red('wrong workflow path', rs=changed(runs, 'workflow_runs', 0, 'path', value='.github/workflows/gate.yml'))
red('dispatch event', rs=changed(runs, 'workflow_runs', 0, 'event', value='workflow_dispatch'))
red('queued run', rs=changed(runs, 'workflow_runs', 0, 'status', value='queued'))
red('failed run', rs=changed(runs, 'workflow_runs', 0, 'conclusion', value='failure'))
red('rerun attempt', rs=changed(runs, 'workflow_runs', 0, 'run_attempt', value=2))
red('boolean run attempt', rs=changed(runs, 'workflow_runs', 0, 'run_attempt', value=True))
red('wrong run SHA', rs=changed(runs, 'workflow_runs', 0, 'head_sha', value='c' * 40))
red('wrong run repository', rs=changed(runs, 'workflow_runs', 0, 'repository', 'id', value=repo + 1))
red('forked head', rs=changed(runs, 'workflow_runs', 0, 'head_repository', 'id', value=repo + 1))
red('partial artifact page', ar=changed(artifacts, 'total_count', value=3))
red('missing required job artifact', ar={'total_count': 1, 'artifacts': [artifacts['artifacts'][0]]})
red('duplicate required job artifact', ar={'total_count': 3,
    'artifacts': artifacts['artifacts'] + [dict(artifacts['artifacts'][0])]})
red('unexpected suite evidence job', ar={'total_count': 3,
    'artifacts': artifacts['artifacts'] + [artifact('other', 1003)]})
red('expired artifact flag', ar=changed(artifacts, 'artifacts', 0, 'expired', value=True))
red('expired artifact timestamp', ar=changed(artifacts, 'artifacts', 0, 'expires_at', value='2026-12-29T12:00:00Z'))
red('empty artifact', ar=changed(artifacts, 'artifacts', 0, 'size_in_bytes', value=0))
red('artifact from another run', ar=changed(artifacts, 'artifacts', 0, 'workflow_run', 'id', value=run_id + 1))
red('artifact for another SHA', ar=changed(artifacts, 'artifacts', 0, 'workflow_run', 'head_sha', value='c' * 40))
red('artifact from another repository', ar=changed(artifacts, 'artifacts', 0, 'workflow_run', 'repository_id', value=repo + 1))
red('artifact from a fork', ar=changed(artifacts, 'artifacts', 0, 'workflow_run', 'head_repository_id', value=repo + 1))
red('wrong archive URL', ar=changed(artifacts, 'artifacts', 0, 'archive_download_url', value='https://example.com/not-artifact'))
red('missing digest', ar=changed(artifacts, 'artifacts', 0, 'digest', value=None))
red('duplicate artifact ID', ar=changed(artifacts, 'artifacts', 1, 'id', value=1001))
ok('unrelated artifact may coexist', ar={'total_count': 3,
    'artifacts': artifacts['artifacts'] + [dict(artifact('other', 1003), name='other')]})

for label, data in [('duplicate JSON key', b'{"id":1,"id":2}'),
                    ('oversized API response', b' ' * (module.MAX_API + 1))]:
    count += 1
    try:
        module.strict_json(data)
    except ValueError:
        print('ok %d - rejects %s' % (count, label))
    else:
        print('not ok %d - accepts %s' % (count, label))
        raise AssertionError(label)

workflow = pathlib.Path(sys.argv[2]).read_text()
count += 1
good = ('gate-push-evidence.py' in workflow and 'artifact-ids:' in workflow and
        'run-id:' in workflow and 'github-token:' in workflow and
        workflow.index('gate-push-evidence.py') < workflow.index('--tier push --tier gate'))
print('%s %d - gate record downloads selected push IDs before verifying both tiers' %
      ('ok' if good else 'not ok', count))
if not good:
    raise SystemExit(1)
print('1..%d' % count)
PY
