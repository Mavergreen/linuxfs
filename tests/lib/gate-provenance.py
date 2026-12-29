#!/usr/bin/env python3
# platform: host-agnostic -- pure validation of GitHub Actions API response JSON
"""Select one run-scoped gate record from complete API response pages.

The run and artifact field names were measured with GitHub Actions release run
52084871488 and its artifacts. The proposed gate.yml workflow does not exist;
its future run behavior is UNVERIFIED. This checks metadata provenance only.
The gate-record payload still needs its own content verification.
"""

import datetime
import io
import json
import os
import re
import stat
import sys
import tempfile
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import suite


GATE_PATH = '.github/workflows/gate.yml'
RECORD_NAME = 'gate-record'
SHA = re.compile(r'[0-9a-fA-F]{40}\Z')
MAX_ARCHIVE_BYTES = 64 << 20
MAX_RECORD_BYTES = 8 << 20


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


def verify_archive(archive, selected, shipyard, macfuse):
    """Verify the downloaded ZIP of ``selected['artifact_id']`` against suite.py.

    The caller must fetch that exact artifact ID from GitHub after ``select``
    and supply shipyard and macFUSE pins from the trusted candidate checkout.
    No ZIP member is extracted; ancillary evidence may be present, but exactly
    one root gate-record.json must be present and pass the push and gate tiers.
    The record's completeness still depends on trusted gate.yml running
    suite.py record over this run's evidence; arbitrary ZIPs cannot prove it.
    """
    if (not isinstance(selected, dict) or not isinstance(selected.get('sha'), str) or
            not SHA.fullmatch(selected['sha']) or
            not isinstance(shipyard, str) or not shipyard or
            not isinstance(macfuse, str) or not macfuse or
            not isinstance(archive, bytes) or not 0 < len(archive) <= MAX_ARCHIVE_BYTES):
        raise ValueError('invalid selected artifact or downloaded ZIP size')
    _id(selected.get('run_id'), 'selected run ID')
    _id(selected.get('artifact_id'), 'selected artifact ID')
    try:
        with zipfile.ZipFile(io.BytesIO(archive)) as zipped:
            members = zipped.infolist()
            if not members or len(members) > 4096:
                raise ValueError('invalid artifact member count')
            seen = set()
            records = []
            for member in members:
                name = member.filename
                parts = name.split('/')
                if member.is_dir() and parts[-1] == '':
                    parts = parts[:-1]
                mode = (member.external_attr >> 16) & 0o170000
                if (not parts or any(part in ('', '.', '..') for part in parts) or
                        name.startswith('/') or '\\' in name or re.match(r'^[A-Za-z]:', name) or
                        mode == stat.S_IFLNK or name in seen):
                    raise ValueError('unsafe or duplicate artifact member')
                seen.add(name)
                if name == 'gate-record.json':
                    records.append(member)
            if len(records) != 1 or records[0].is_dir() or not 0 < records[0].file_size <= MAX_RECORD_BYTES:
                raise ValueError('artifact needs one bounded root gate-record.json')
            with zipped.open(records[0]) as source:
                raw = source.read(MAX_RECORD_BYTES + 1)
            if not 0 < len(raw) <= MAX_RECORD_BYTES:
                raise ValueError('gate record is empty or oversized')
    except (zipfile.BadZipFile, OSError, EOFError, RuntimeError) as error:
        raise ValueError('invalid gate record ZIP: %s' % error)
    def unique_keys(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError('duplicate gate record JSON key: %s' % key)
            result[key] = value
        return result

    try:
        record = json.loads(raw.decode('utf-8'), object_pairs_hook=unique_keys)
    except (UnicodeError, ValueError) as error:
        raise ValueError('invalid gate record JSON: %s' % error)
    if (not isinstance(record, dict) or type(record.get('schema')) is not int or record['schema'] != 2 or
            record.get('passed') is not True or not isinstance(record.get('refused'), list) or
            not isinstance(record.get('tests'), dict) or not isinstance(record.get('tiers'), list) or
            len(record['tiers']) != 2 or not all(isinstance(tier, str) for tier in record['tiers']) or
            set(record['tiers']) != {'push', 'gate'}):
        raise ValueError('invalid gate record shape or tiers')
    with tempfile.TemporaryDirectory(prefix='linuxfs-gate-record.') as temporary:
        path = os.path.join(temporary, 'gate-record.json')
        with open(path, 'wb') as target:
            target.write(raw)
        refused = suite.verify({'record': path, 'sha': selected['sha'].lower(),
                                'shipyard': shipyard, 'macfuse': macfuse, 'tier': ['push', 'gate']})
    if refused:
        raise ValueError('gate record payload refused: ' + '; '.join(refused))
    return record
