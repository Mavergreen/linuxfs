#!/usr/bin/env python3
# platform: host-agnostic -- pure validation of GitHub Actions API response JSON
"""Select one run-scoped gate record from complete API response pages.

The run and artifact field names were measured with GitHub Actions release run
52084871488 and its artifacts. The proposed gate.yml workflow does not exist;
its future run behavior is UNVERIFIED. This checks metadata provenance only.
The gate-record payload still needs its own content verification.
"""

import datetime
import re


GATE_PATH = '.github/workflows/gate.yml'
RECORD_NAME = 'gate-record'
SHA = re.compile(r'[0-9a-fA-F]{40}\Z')


def _id(value, what):
    if type(value) is not int or value <= 0:
        raise ValueError('%s must be a positive integer' % what)
    return value


def _same_id(value, expected):
    return type(value) is int and value == expected


def _page(response, key):
    if not isinstance(response, dict) or type(response.get('total_count')) is not int:
        raise ValueError('invalid %s response count' % key)
    items = response.get(key)
    if not isinstance(items, list) or response['total_count'] != len(items):
        raise ValueError('incomplete %s response page' % key)
    if not all(isinstance(item, dict) for item in items):
        raise ValueError('invalid %s item' % key)
    return items


def _time(value):
    if not isinstance(value, str):
        raise ValueError('artifact expiry timestamp missing')
    try:
        stamp = datetime.datetime.fromisoformat(value.replace('Z', '+00:00'))
    except ValueError:
        raise ValueError('artifact expiry timestamp invalid')
    if stamp.tzinfo is None:
        raise ValueError('artifact expiry timestamp has no timezone')
    return stamp


def select(runs, artifacts, candidate_sha, run_id, repository_id, now):
    """Return run/artifact IDs only when the selected run and record match exactly.

    ``runs`` is one complete workflow-runs API page, ``artifacts`` one complete
    run-scoped artifacts API page. The caller supplies the selected run ID;
    this function never falls back to an older successful run of the same SHA.
    """
    if not isinstance(candidate_sha, str) or not SHA.fullmatch(candidate_sha):
        raise ValueError('candidate SHA must be exactly 40 hex digits')
    sha = candidate_sha.lower()
    _id(run_id, 'selected run ID')
    _id(repository_id, 'repository ID')
    if not isinstance(now, datetime.datetime) or now.tzinfo is None:
        raise ValueError('current time must include a timezone')

    matches = [run for run in _page(runs, 'workflow_runs') if _same_id(run.get('id'), run_id)]
    if len(matches) != 1:
        raise ValueError('selected run is missing or duplicated')
    run = matches[0]
    if (run.get('path') != GATE_PATH or run.get('head_sha') != sha or
            run.get('event') not in ('workflow_dispatch', 'schedule') or
            run.get('status') != 'completed' or run.get('conclusion') != 'success' or
            type(run.get('run_attempt')) is not int or run['run_attempt'] != 1 or
            not isinstance(run.get('repository'), dict) or
            not isinstance(run.get('head_repository'), dict) or
            not _same_id(run['repository'].get('id'), repository_id) or
            not _same_id(run['head_repository'].get('id'), repository_id)):
        raise ValueError('selected run is not a first-attempt successful gate run for the candidate')

    records = [item for item in _page(artifacts, 'artifacts') if item.get('name') == RECORD_NAME]
    if len(records) != 1:
        raise ValueError('selected run must have exactly one gate-record artifact')
    record = records[0]
    scope = record.get('workflow_run')
    if (record.get('expired') is not False or _time(record.get('expires_at')) <= now or
            type(record.get('size_in_bytes')) is not int or record['size_in_bytes'] <= 0 or
            not isinstance(scope, dict) or not _same_id(scope.get('id'), run_id) or
            scope.get('head_sha') != sha or
            not _same_id(scope.get('repository_id'), repository_id) or
            not _same_id(scope.get('head_repository_id'), repository_id)):
        raise ValueError('gate-record artifact is empty, expired, or belongs to another run')
    artifact_id = _id(record.get('id'), 'gate-record artifact ID')
    return {'run_id': run_id, 'artifact_id': artifact_id, 'sha': sha}
