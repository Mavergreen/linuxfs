#!/bin/sh
# platform: host-agnostic -- synthetic GitHub Actions API responses only
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
python3 -B - "$ROOT/tests/lib/gate-provenance.py" "$ROOT/.github/workflows/gate.yml" <<'PY'
import copy
import contextlib
import datetime
import hashlib
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import urllib.error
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

with tempfile.TemporaryDirectory(prefix='gate-candidate.') as candidate_root:
    os.makedirs(os.path.join(candidate_root, 'components', 'macfuse'))
    pin = os.path.join(candidate_root, 'components', 'macfuse', 'version')
    with open(pin, 'w') as f:
        f.write('5.5.0-mavericks.33\n')
    subprocess.check_call(['git', '-C', candidate_root, 'init', '-q'])
    subprocess.check_call(['git', '-C', candidate_root, 'config', 'user.email', 'test@example.invalid'])
    subprocess.check_call(['git', '-C', candidate_root, 'config', 'user.name', 'test'])
    subprocess.check_call(['git', '-C', candidate_root, 'add', 'components/macfuse/version'])
    subprocess.check_call(['git', '-C', candidate_root, 'commit', '-qm', 'candidate'])
    candidate_sha = subprocess.check_output(['git', '-C', candidate_root, 'rev-parse', 'HEAD']).decode().strip()
    local_run = changed(run, 'head_sha', value=candidate_sha)
    local_artifact = changed(artifact, 'workflow_run', 'head_sha', value=candidate_sha)
    local_artifact['archive_download_url'] = ('https://api.github.com/repos/Mavergreen/linuxfs/'
                                               'actions/artifacts/67890/zip')
    local_artifact['expires_at'] = '2099-01-01T00:00:00Z'
    local_record = changed(record, 'sha', value=candidate_sha)
    local_zip = payload(local_record)
    local_artifact['digest'] = 'sha256:' + hashlib.sha256(local_zip).hexdigest()
    repo_path = 'repos/Mavergreen/linuxfs'
    runs_path = repo_path + '/actions/workflows/gate.yml/runs?head_sha=' + candidate_sha + '&per_page=100&page=1'
    artifacts_path = repo_path + '/actions/runs/12345/artifacts?per_page=100&page=1'
    zip_path = repo_path + '/actions/artifacts/67890/zip'
    replies = {repo_path: json.dumps({'id': repo, 'full_name': 'Mavergreen/linuxfs'}).encode(),
               runs_path: json.dumps({'total_count': 1, 'workflow_runs': [local_run]}).encode(),
               artifacts_path: json.dumps({'total_count': 1, 'artifacts': [local_artifact]}).encode(),
               zip_path: local_zip}

    def fetch(path, limit):
        assert path in replies, path
        return replies[path]

    count += 1
    said = io.StringIO()
    with contextlib.redirect_stdout(said):
        cli_rc = module.main(['--root', candidate_root, '--sha', candidate_sha,
                              '--run-id', str(run_id), '--shipyard', '1.0.5'], fetch=fetch)
    assert cli_rc == 0 and 'artifact 67890, SHA ' + candidate_sha in said.getvalue()
    print('ok %d - CLI verifies explicit candidate and selected run with fake API' % count)

    def remote_red(name, replacement=None, sha_override=None):
        global count
        count += 1
        try:
            module.verify_remote(candidate_root, sha_override or candidate_sha, run_id, '1.0.5',
                                 replacement or fetch, now)
        except ValueError:
            print('ok %d - rejects %s' % (count, name))
        else:
            raise AssertionError('accepted ' + name)

    count += 1
    got = module.verify_remote(candidate_root, candidate_sha, run_id, '1.0.5', fetch, now)
    assert got['sha'] == candidate_sha
    print('ok %d - candidate HEAD and pin, exact run/artifact API paths and record' % count)
    remote_red('candidate SHA different from checkout HEAD', sha_override=other_sha)
    with open(pin, 'w') as f:
        f.write('wrong-working-tree-pin\n')
    count += 1
    got = module.verify_remote(candidate_root, candidate_sha, run_id, '1.0.5', fetch, now)
    assert got['sha'] == candidate_sha
    print('ok %d - dirty working pin cannot replace committed candidate pin' % count)
    bad = dict(replies, **{repo_path: json.dumps({'id': repo, 'full_name': 'attacker/linuxfs'}).encode()})
    remote_red('off-repo identity', replacement=lambda path, limit: bad[path])
    bad = dict(replies, **{artifacts_path: json.dumps({'total_count': 1, 'artifacts': [
        changed(local_artifact, 'archive_download_url', value='https://evil.invalid/zip')]}).encode()})
    remote_red('off-repo artifact URL', replacement=lambda path, limit: bad[path])
    bad = dict(replies, **{artifacts_path: json.dumps({'total_count': 1, 'artifacts': [
        changed(local_artifact, 'digest', value='sha256:' + '0' * 64)]}).encode()})
    remote_red('artifact digest mismatch', replacement=lambda path, limit: bad[path])
    missing_digest = dict(local_artifact)
    del missing_digest['digest']
    bad = dict(replies, **{artifacts_path: json.dumps({'total_count': 1, 'artifacts': [missing_digest]}).encode()})
    remote_red('missing artifact digest', replacement=lambda path, limit: bad[path])
    bad = dict(replies, **{runs_path: b'{'})
    remote_red('malformed API JSON', replacement=lambda path, limit: bad[path])
    earlier = [changed(local_run, 'id', value=20000 + i) for i in range(100)]
    page2 = runs_path[:-1] + '2'
    multi = dict(replies, **{runs_path: json.dumps({'total_count': 101, 'workflow_runs': earlier}).encode(),
                             page2: json.dumps({'total_count': 101, 'workflow_runs': [local_run]}).encode()})
    count += 1
    assert module.verify_remote(candidate_root, candidate_sha, run_id, '1.0.5',
                                lambda path, limit: multi[path], now)['sha'] == candidate_sha
    print('ok %d - selected run on complete second API page' % count)
    repeated = dict(replies, **{runs_path: json.dumps({'total_count': 101,
        'workflow_runs': earlier[:99] + [local_run]}).encode(),
        page2: json.dumps({'total_count': 101, 'workflow_runs': [earlier[0]]}).encode()})
    remote_red('duplicate unrelated run hides a missing page entry', replacement=lambda path, limit: repeated[path])
    bad = dict(multi, **{page2: json.dumps({'total_count': 101, 'workflow_runs': []}).encode()})
    remote_red('incomplete second runs page', replacement=lambda path, limit: bad[path])
    unrelated = [dict(local_artifact, id=30000 + i, name='unrelated-%d' % i) for i in range(100)]
    repeated = dict(replies, **{artifacts_path: json.dumps({'total_count': 101,
        'artifacts': [local_artifact] + unrelated[:99]}).encode(),
        artifacts_path[:-1] + '2': json.dumps({'total_count': 101, 'artifacts': [unrelated[0]]}).encode()})
    remote_red('duplicate unrelated artifact hides a missing page entry', replacement=lambda path, limit: repeated[path])
    bad = dict(replies, **{artifacts_path: json.dumps({'total_count': 101, 'artifacts': unrelated}).encode(),
                           artifacts_path[:-1] + '2': json.dumps({'total_count': 101, 'artifacts': []}).encode()})
    remote_red('incomplete second artifacts page', replacement=lambda path, limit: bad[path])
    bad = dict(replies, **{zip_path: b'not a ZIP'})
    remote_red('selected artifact download is invalid', replacement=lambda path, limit: bad[path])

    class Response:
        def __init__(self, url, data): self.url, self.data = url, data
        def __enter__(self): return self
        def __exit__(self, *args): return False
        def geturl(self): return self.url
        def read(self, limit): return self.data[:limit]

    class Redirect:
        def __init__(self, location, twice=False):
            self.location, self.twice, self.requests = location, twice, []
        def open(self, request, timeout):
            self.requests.append(request)
            if len(self.requests) == 1 or self.twice:
                raise urllib.error.HTTPError(request.full_url, 302, 'Found',
                                             {'Location': self.location}, None)
            return Response(self.location, local_zip)

    signed = 'https://signed.example.invalid/artifact.zip?sig=opaque'
    redirect = Redirect(signed)
    count += 1
    assert module.https_fetch(zip_path, module.MAX_ARCHIVE_BYTES, 'secret', opener=redirect) == local_zip
    assert len(redirect.requests) == 2
    assert redirect.requests[0].get_header('Authorization') == 'Bearer secret'
    assert not redirect.requests[1].has_header('Authorization')
    print('ok %d - one HTTPS artifact redirect never forwards Authorization' % count)
    for label, location, twice in (('malformed artifact Location', 'not-a-URL', False),
                                   ('HTTP artifact redirect', 'http://signed.example.invalid/zip', False),
                                   ('second artifact redirect', signed, True)):
        count += 1
        try:
            module.https_fetch(zip_path, module.MAX_ARCHIVE_BYTES, 'secret', opener=Redirect(location, twice))
        except ValueError:
            print('ok %d - rejects %s' % (count, label))
        else:
            raise AssertionError('accepted ' + label)
    count += 1
    try:
        module.https_fetch('repos/other/project/actions/artifacts/1/zip', 100, 'secret', opener=Redirect(signed))
    except ValueError:
        print('ok %d - rejects off-repo initial API URL' % count)
    else:
        raise AssertionError('accepted off-repo initial API URL')
    class Direct:
        def __init__(self, data): self.data = data
        def open(self, request, timeout): return Response(request.full_url, self.data)
    for label, data in (('empty API response', b''), ('oversized API response', b'x' * 11)):
        count += 1
        try:
            module.https_fetch(repo_path, 10, 'secret', opener=Direct(data))
        except ValueError:
            print('ok %d - rejects %s' % (count, label))
        else:
            raise AssertionError('accepted ' + label)

def workflow_contract(source):
    source = '\n'.join(line for line in source.splitlines() if not line.lstrip().startswith('#'))
    def block(name):
        match = __import__('re').search(r'(?ms)^  ' + name + r':\n(.*?)(?=^  [\w-]+:|\Z)', source)
        return match.group(1) if match else ''
    linux, record_job = block('gate-linux'), block('gate-record')
    required = ('workflow_dispatch:', 'candidate_sha:', 'required: true', 'schedule:', 'cron:')
    if not all(word in source for word in required) or not linux or not record_job:
        return False
    if not all(word in linux for word in ('ref: "${{ github.sha }}"', 'git rev-parse HEAD',
           '"$CANDIDATE_SHA" = "$GITHUB_SHA"', 'evidence.sh start gate-linux',
           'suite.py list gate-linux', 'evidence.sh suite', 'run-repo-tests.sh',
           'suite-evidence-gate-linux-a${{ github.run_attempt }}')):
        return False
    if not all(word in record_job for word in ('needs: [gate-linux]', 'always()',
           'ref: "${{ github.sha }}"', '"$CANDIDATE_SHA" = "$GITHUB_SHA"',
           'suite-evidence-gate-linux-a${{ github.run_attempt }}', 'github-runs.py',
           'git show HEAD:components/macfuse/version', '--macfuse "$PIN"',
           'suite.py record --root', 'suite.py verify --record',
           'name: gate-record', 'if: ${{ success() }}')):
        return False
    a, b, c = (record_job.find(word) for word in ('suite.py record --root', 'suite.py verify --record', 'name: gate-record'))
    return (0 <= a < b < c and '--tier push --tier gate' in record_job[a:b] and
            '--tier push --tier gate' in record_job[b:c] and 'continue-on-error:' not in record_job)

with open(sys.argv[2]) as f:
    workflow = f.read()
count += 1
assert workflow_contract(workflow), 'gate.yml does not enforce the candidate, evidence and verified record'
print('ok %d - gate workflow exact candidate, own evidence and verified-only record' % count)
with tempfile.TemporaryDirectory(prefix='gate-empty-job.') as empty:
    os.mkdir(os.path.join(empty, 'tests'))
    suite_file = os.path.join(empty, 'tests', 'SUITE')
    with open(suite_file, 'w') as f:
        f.write('tests/a-test.sh linux push build\n')
    command = [sys.executable, module.suite.__file__, 'list', 'gate-linux', empty]
    no_rows = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    count += 1
    assert no_rows.returncode == 1 and b'lists no test for job gate-linux' in no_rows.stderr
    print('ok %d - an empty gate-linux catalog job refuses before execution' % count)
    with open(suite_file, 'a') as f:
        f.write('tests/b-test.sh linux gate gate-linux\n')
    one_row = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    count += 1
    assert one_row.returncode == 0 and one_row.stdout == b'tests/b-test.sh\n'
    print('ok %d - a listed gate-tier row is runnable by gate-linux' % count)
for label, old, new in (
        ('record gate tier', 'suite.py record --root', 'suite.py record-wrong --root'),
        ('verify gate tier', 'suite.py verify --record', 'suite.py verify-wrong --record'),
        ('record tier flag', '--tier push --tier gate', '--tier push'),
        ('successful-only upload', 'if: ${{ success() }}', 'if: ${{ always() }}'),
        ('exact candidate', '"$CANDIDATE_SHA" = "$GITHUB_SHA"', '"$CANDIDATE_SHA" != "$GITHUB_SHA"'),
        ('no empty gate job', 'suite.py list gate-linux', 'suite.py list missing-gate-job')):
    assert old in workflow, label
    count += 1
    assert not workflow_contract(workflow.replace(old, new, 1)), label + ' change stayed green'
    print('ok %d - rejects weakened %s' % (count, label))
print('1..%d' % count)
PY
