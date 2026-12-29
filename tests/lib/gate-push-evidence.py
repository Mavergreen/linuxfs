#!/usr/bin/env python3
# platform: host-agnostic -- pure selector fixtures; CLI uses the GitHub Actions API
"""Select one exact-SHA release.yml push run and all push-tier evidence IDs.

usage: gate-push-evidence.py ROOT CANDIDATE_SHA OUT_JSON
The first gate workflow slice refuses when the SHA has any second release.yml
run, including a dispatch or earlier failure. Recovery policy is UNVERIFIED.
"""
import datetime
import json
import os
import pathlib
import re
import runpy
import subprocess
import sys

REPOSITORY = 'Mavergreen/linuxfs'
REPO_PATH = 'repos/' + REPOSITORY
SHA = re.compile(r'[0-9a-f]{40}')
DIGEST = re.compile(r'sha256:[0-9a-f]{64}')
JOB = re.compile(r'[a-z][a-z0-9-]*')
MAX_API = 2 * 1024 * 1024


def positive_id(value, label):
    if type(value) is not int or value <= 0:
        raise ValueError('%s must be a positive integer' % label)
    return value


def page(document, key):
    if (not isinstance(document, dict) or type(document.get('total_count')) is not int or
            document['total_count'] < 0 or not isinstance(document.get(key), list) or
            document['total_count'] != len(document[key])):
        raise ValueError('incomplete %s API page' % key)
    return document[key]


def expires_at(text):
    if not isinstance(text, str) or not re.fullmatch(r'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ', text):
        raise ValueError('artifact expiry missing or not UTC')
    try:
        return datetime.datetime.strptime(text, '%Y-%m-%dT%H:%M:%SZ').replace(
            tzinfo=datetime.timezone.utc)
    except ValueError:
        raise ValueError('artifact expiry invalid')


def select(runs_page, artifacts_page, sha, repository_id, jobs, now):
    """Fail closed unless a sole completed first-attempt push owns every job."""
    if not isinstance(sha, str) or not SHA.fullmatch(sha):
        raise ValueError('candidate SHA must be exactly 40 lowercase hex digits')
    positive_id(repository_id, 'repository ID')
    if (not isinstance(now, datetime.datetime) or now.tzinfo is None or
            not isinstance(jobs, (set, list, tuple)) or not jobs or
            any(not isinstance(j, str) or not JOB.fullmatch(j) for j in jobs) or
            len(jobs) != len(set(jobs))):
        raise ValueError('invalid time or push job set')
    runs = page(runs_page, 'workflow_runs')
    if len(runs) != 1 or not isinstance(runs[0], dict):
        raise ValueError('candidate must have exactly one release.yml run across events')
    run = runs[0]
    run_id = positive_id(run.get('id'), 'release run ID')
    if (run.get('path') != '.github/workflows/release.yml' or
            run.get('head_sha') != sha or run.get('event') != 'push' or
            run.get('status') != 'completed' or run.get('conclusion') != 'success' or
            type(run.get('run_attempt')) is not int or run['run_attempt'] != 1 or
            not isinstance(run.get('repository'), dict) or
            not isinstance(run.get('head_repository'), dict) or
            run['repository'].get('id') != repository_id or
            run['head_repository'].get('id') != repository_id or
            type(run['repository'].get('id')) is not int or
            type(run['head_repository'].get('id')) is not int):
        raise ValueError('selected release run is not one exact-SHA successful push attempt')
    artifacts = page(artifacts_page, 'artifacts')
    wanted = {'suite-evidence-%s-a1' % job for job in jobs}
    found = {}
    for artifact in artifacts:
        if not isinstance(artifact, dict):
            raise ValueError('artifact is not an object')
        name = artifact.get('name')
        if not isinstance(name, str):
            raise ValueError('artifact name missing')
        if not name.startswith('suite-evidence-'):
            continue
        if name not in wanted or name in found:
            raise ValueError('unexpected or duplicate push evidence artifact: %s' % name)
        artifact_id = positive_id(artifact.get('id'), 'artifact ID')
        scope = artifact.get('workflow_run')
        if (artifact.get('expired') is not False or
                expires_at(artifact.get('expires_at')) <= now or
                type(artifact.get('size_in_bytes')) is not int or
                artifact['size_in_bytes'] <= 0 or
                not isinstance(scope, dict) or
                scope.get('id') != run_id or type(scope.get('id')) is not int or
                scope.get('head_sha') != sha or
                scope.get('repository_id') != repository_id or
                type(scope.get('repository_id')) is not int or
                scope.get('head_repository_id') != repository_id or
                type(scope.get('head_repository_id')) is not int or
                artifact.get('archive_download_url') !=
                'https://api.github.com/%s/actions/artifacts/%d/zip' % (REPO_PATH, artifact_id) or
                not isinstance(artifact.get('digest'), str) or
                not DIGEST.fullmatch(artifact['digest'])):
            raise ValueError('push evidence artifact is empty, expired, or from another run')
        found[name] = artifact_id
    if set(found) != wanted or len(set(found.values())) != len(found):
        raise ValueError('push evidence is missing a required job or repeats an artifact ID')
    return {'run_id': run_id, 'artifact_ids': [found[name] for name in sorted(wanted)],
            'sha': sha, 'jobs': sorted(jobs)}


def strict_json(data):
    def distinct(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError('duplicate API JSON key: %s' % key)
            result[key] = value
        return result
    if not isinstance(data, bytes) or not 0 < len(data) <= MAX_API:
        raise ValueError('missing or oversized API response')
    return json.loads(data.decode('utf-8'), object_pairs_hook=distinct)


def gh_api(path):
    result = subprocess.run(['gh', 'api', path], stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, timeout=30)
    if result.returncode:
        raise ValueError('GitHub API request failed: %s' % path)
    return strict_json(result.stdout)


def lookup(root, sha, fetch=gh_api, now=None):
    if not isinstance(sha, str) or not SHA.fullmatch(sha):
        raise ValueError('candidate SHA must be exactly 40 lowercase hex digits')
    head = subprocess.run(['git', '-C', str(root), 'rev-parse', 'HEAD'],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=15)
    if head.returncode or head.stdout.decode('ascii', 'replace').strip() != sha:
        raise ValueError('candidate checkout HEAD differs from exact SHA')
    suite = runpy.run_path(str(pathlib.Path(root) / 'tests/lib/suite.py'))['Suite'](str(root))
    if suite.wrong:
        raise ValueError('candidate suite catalog is invalid')
    jobs = sorted({job for entry in suite.entries if entry['tier'] == 'push'
                   for job in entry['jobs']})
    repository = fetch(REPO_PATH)
    if (not isinstance(repository, dict) or repository.get('full_name') != REPOSITORY or
            type(repository.get('id')) is not int or repository['id'] <= 0):
        raise ValueError('fixed repository identity differs')
    runs = fetch(REPO_PATH + '/actions/workflows/release.yml/runs?head_sha=' +
                 sha + '&per_page=100&page=1')
    run_list = page(runs, 'workflow_runs')
    if len(run_list) != 1 or not isinstance(run_list[0], dict):
        raise ValueError('candidate must have exactly one release.yml run')
    run_id = positive_id(run_list[0].get('id'), 'release run ID')
    artifacts = fetch(REPO_PATH + '/actions/runs/%d/artifacts?per_page=100&page=1' % run_id)
    return select(runs, artifacts, sha, repository['id'], jobs,
                  now if now is not None else datetime.datetime.now(datetime.timezone.utc))


def main(argv):
    if len(argv) != 4:
        print(__doc__, file=sys.stderr)
        return 2
    root, sha, target = pathlib.Path(argv[1]), argv[2], pathlib.Path(argv[3])
    try:
        selected = lookup(root, sha)
        target.parent.mkdir(parents=True, exist_ok=True)
        temporary = target.with_name(target.name + '.part')
        temporary.write_text(json.dumps(selected, sort_keys=True) + '\n')
        os.replace(temporary, target)
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        print('gate-push-evidence: %s' % error, file=sys.stderr)
        return 1
    print('selected exact-SHA push run %d with %d evidence artifacts' %
          (selected['run_id'], len(selected['artifact_ids'])))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
