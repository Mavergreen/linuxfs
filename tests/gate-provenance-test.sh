#!/bin/sh
# platform: host-agnostic -- synthetic GitHub Actions API responses only
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
python3 -B - "$ROOT/tests/lib/gate-provenance.py" <<'PY'
import copy
import datetime
import importlib.util
import io
import json
import sys
import warnings
import zipfile

spec = importlib.util.spec_from_file_location('gate_provenance', sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
sha = 'a' * 40
other_sha = 'b' * 40
repo = 1467830398
run_id = 12345
now = datetime.datetime(2026, 12, 29, 12, tzinfo=datetime.timezone.utc)
run = {'id': run_id, 'name': 'gate', 'path': '.github/workflows/gate.yml',
       'head_sha': sha, 'status': 'completed', 'conclusion': 'success',
       'event': 'workflow_dispatch', 'run_attempt': 1,
       'repository': {'id': repo}, 'head_repository': {'id': repo}}
artifact = {'id': 67890, 'name': 'gate-record', 'expired': False,
            'expires_at': '2027-01-01T00:00:00Z', 'size_in_bytes': 512,
            'workflow_run': {'id': run_id, 'head_sha': sha,
                             'repository_id': repo, 'head_repository_id': repo}}
runs = {'total_count': 1, 'workflow_runs': [run]}
artifacts = {'total_count': 1, 'artifacts': [artifact]}
count = 0

def select(rs=runs, ar=artifacts, candidate=sha, selected=run_id, repository=repo):
    return module.select(rs, ar, candidate, selected, repository, now)

def ok(name, rs=runs, ar=artifacts, **kwargs):
    global count
    count += 1
    result = select(rs, ar, **kwargs)
    assert result == {'run_id': run_id, 'artifact_id': 67890, 'sha': sha}, result
    print('ok %d - %s' % (count, name))

def red(name, rs=runs, ar=artifacts, **kwargs):
    global count
    count += 1
    try:
        select(rs, ar, **kwargs)
    except ValueError:
        print('ok %d - rejects %s' % (count, name))
    else:
        raise AssertionError('accepted ' + name)

def changed(obj, *keys, value):
    result = copy.deepcopy(obj)
    item = result
    for key in keys[:-1]:
        item = item[key]
    item[keys[-1]] = value
    return result

ok('exact completed successful gate run and its one live record')
ok('scheduled gate run', rs=changed(runs, 'workflow_runs', 0, 'event', value='schedule'))
red('short candidate SHA', candidate='abc')
red('non-hex candidate SHA', candidate='z' * 40)
red('absent selected run', selected=run_id + 1)
red('partial runs page', rs=changed(runs, 'total_count', value=2))
red('duplicate selected run', rs={'total_count': 2, 'workflow_runs': [run, run]})
red('wrong workflow path', rs=changed(runs, 'workflow_runs', 0, 'path', value='.github/workflows/release.yml'))
red('push-triggered gate run', rs=changed(runs, 'workflow_runs', 0, 'event', value='push'))
red('queued run', rs=changed(runs, 'workflow_runs', 0, 'status', value='queued'))
red('failed run', rs=changed(runs, 'workflow_runs', 0, 'conclusion', value='failure'))
red('rerun with ambiguous attempt artifacts', rs=changed(runs, 'workflow_runs', 0, 'run_attempt', value=2))
red('different run SHA', rs=changed(runs, 'workflow_runs', 0, 'head_sha', value=other_sha))
red('different run repository', rs=changed(runs, 'workflow_runs', 0, 'repository', 'id', value=repo + 1))
red('forked head repository', rs=changed(runs, 'workflow_runs', 0, 'head_repository', 'id', value=repo + 1))
red('partial artifacts page', ar=changed(artifacts, 'total_count', value=2))
red('missing gate-record artifact', ar={'total_count': 0, 'artifacts': []})
red('duplicate gate-record artifact', ar={'total_count': 2, 'artifacts': [artifact, artifact]})
red('expired artifact flag', ar=changed(artifacts, 'artifacts', 0, 'expired', value=True))
red('expired artifact timestamp', ar=changed(artifacts, 'artifacts', 0, 'expires_at', value='2026-12-29T12:00:00Z'))
red('empty artifact', ar=changed(artifacts, 'artifacts', 0, 'size_in_bytes', value=0))
red('artifact from another run', ar=changed(artifacts, 'artifacts', 0, 'workflow_run', 'id', value=run_id + 1))
red('artifact for another SHA', ar=changed(artifacts, 'artifacts', 0, 'workflow_run', 'head_sha', value=other_sha))
red('artifact from another repository', ar=changed(artifacts, 'artifacts', 0, 'workflow_run', 'repository_id', value=repo + 1))
red('artifact from a fork', ar=changed(artifacts, 'artifacts', 0, 'workflow_run', 'head_repository_id', value=repo + 1))
small_repo_run = changed(changed(runs, 'workflow_runs', 0, 'repository', 'id', value=1),
                         'workflow_runs', 0, 'head_repository', 'id', value=1)
small_repo_artifact = changed(changed(artifacts, 'artifacts', 0, 'workflow_run', 'repository_id', value=1),
                              'artifacts', 0, 'workflow_run', 'head_repository_id', value=1)
red('boolean run repository ID', rs=changed(small_repo_run, 'workflow_runs', 0, 'repository', 'id', value=True),
    ar=small_repo_artifact, repository=1)
red('boolean artifact repository ID', rs=small_repo_run,
    ar=changed(small_repo_artifact, 'artifacts', 0, 'workflow_run', 'repository_id', value=True), repository=1)
extra = dict(artifact, id=67891, name='unrelated')
ok('unrelated artifact does not replace the sole gate record', ar={'total_count': 2, 'artifacts': [artifact, extra]})

gate_job = {'ok': 1, 'exit': [0], 'not_ok': 0, 'skip': 0, 'todo': 0, 'retried': 0}
record = {'schema': 2, 'sha': sha, 'shipyard': '1.0.5', 'macfuse': '5.5.0-mavericks.33',
          'tiers': ['push', 'gate'], 'passed': True, 'refused': [],
          'tests': {'gate-test': {'tier': 'gate', 'jobs': {'gate-job': gate_job}}}}

def archive(entries):
    out = io.BytesIO()
    with warnings.catch_warnings():
        warnings.simplefilter('ignore', UserWarning)
        with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
            for name, data in entries:
                z.writestr(name, data)
    return out.getvalue()

def payload(data=record, entries=None):
    if entries is None:
        entries = [('gate-record.json', json.dumps(data).encode('utf-8'))]
    return archive(entries)

def payload_ok(name, blob=None):
    global count
    count += 1
    got = module.verify_archive(payload() if blob is None else blob,
                                select(), '1.0.5', '5.5.0-mavericks.33')
    assert got['sha'] == sha, got
    print('ok %d - %s' % (count, name))

def payload_red(name, blob, chosen=None):
    global count
    count += 1
    try:
        module.verify_archive(blob, select() if chosen is None else chosen,
                              '1.0.5', '5.5.0-mavericks.33')
    except ValueError:
        print('ok %d - rejects %s' % (count, name))
    else:
        raise AssertionError('accepted ' + name)

payload_ok('one root record with matching release fields and gate checks')
payload_red('missing root record', archive([('other.json', b'{}')]))
payload_red('duplicate root record', archive([('gate-record.json', b'{}'),
                                              ('gate-record.json', json.dumps(record).encode('utf-8'))]))
payload_red('traversal member', archive([('../escape', b'x'), ('gate-record.json', json.dumps(record).encode('utf-8'))]))
payload_red('malformed JSON', archive([('gate-record.json', b'{')]))
payload_red('invalid UTF-8', archive([('gate-record.json', b'"\xff"')]))
raw = json.dumps(record)
sha_field = '"sha": "' + sha + '"'
assert sha_field in raw
payload_red('duplicate top-level SHA keys', archive([('gate-record.json',
    raw.replace(sha_field, '"sha": "' + other_sha + '", ' + sha_field, 1).encode('utf-8'))]))
tier_field = '"tier": "gate"'
assert tier_field in raw
payload_red('duplicate nested tier keys', archive([('gate-record.json',
    raw.replace(tier_field, '"tier": "push", ' + tier_field, 1).encode('utf-8'))]))
payload_red('selected artifact without run and artifact IDs', payload(), chosen={'sha': sha})
payload_red('boolean selected artifact ID', payload(), chosen={'sha': sha, 'run_id': run_id, 'artifact_id': True})
for label, key, value in (('wrong SHA', 'sha', other_sha), ('wrong shipyard', 'shipyard', 'old'),
                          ('wrong macFUSE', 'macfuse', 'old'), ('no gate tier', 'tiers', ['push']),
                          ('forged tiers string', 'tiers', 'push gate'), ('failed record', 'passed', False),
                          ('refused record', 'refused', ['unrun test']), ('wrong schema', 'schema', 1)):
    payload_red(label, payload(changed(record, key, value=value)))
payload_red('gate tier without a passing gate job', payload(changed(record, 'tests', value={})))
old_limit = module.MAX_RECORD_BYTES
module.MAX_RECORD_BYTES = 64
try:
    payload_red('record over the size limit', payload())
finally:
    module.MAX_RECORD_BYTES = old_limit
print('1..%d' % count)
PY
