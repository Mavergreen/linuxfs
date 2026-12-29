#!/usr/bin/env python3
# platform: host-agnostic -- GitHub Actions API HTTPS fetch and local candidate checkout
"""Select, fetch and verify one run-scoped gate record for an exact checkout.

The run and artifact fields were measured with release run 52084871488.
Its artifact 17968872501 was fetched via https_fetch: 264867 ZIP bytes and
SHA-256 equal to the API digest. This measures the existing release workflow;
the proposed gate.yml workflow does not exist and remains UNVERIFIED.
Only a trusted gate.yml producer can attest complete test coverage.
"""

import datetime
import argparse
import hashlib
import io
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import suite


GATE_PATH = '.github/workflows/gate.yml'
RECORD_NAME = 'gate-record'
SHA = re.compile(r'[0-9a-fA-F]{40}\Z')
MAX_ARCHIVE_BYTES = 64 << 20
MAX_RECORD_BYTES = 8 << 20
MAX_PAGE_BYTES = 8 << 20
MAX_LIST_ITEMS = 1000
REPOSITORY = 'Mavergreen/linuxfs'
REPO_PATH = 'repos/' + REPOSITORY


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


def _json_response(data, limit):
    if not isinstance(data, bytes) or not 0 < len(data) <= limit:
        raise ValueError('API JSON response is empty or oversized')

    def unique_keys(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError('duplicate API JSON key: %s' % key)
            result[key] = value
        return result

    try:
        return json.loads(data.decode('utf-8'), object_pairs_hook=unique_keys)
    except (UnicodeError, ValueError) as error:
        raise ValueError('invalid API JSON: %s' % error)


def _pages(fetch, path, key):
    """Fetch every fixed-size API page or refuse a changing/incomplete set."""
    items, total, seen_ids = [], None, set()
    for page in range(1, MAX_LIST_ITEMS // 100 + 2):
        separator = '&' if '?' in path else '?'
        response = _json_response(fetch('%s%sper_page=100&page=%d' % (path, separator, page), MAX_PAGE_BYTES), MAX_PAGE_BYTES)
        if (not isinstance(response, dict) or type(response.get('total_count')) is not int or
                not 0 <= response['total_count'] <= MAX_LIST_ITEMS or
                (total is not None and response['total_count'] != total) or
                not isinstance(response.get(key), list) or
                not all(isinstance(item, dict) for item in response[key])):
            raise ValueError('invalid or changing %s API page' % key)
        total = response['total_count']
        want = min(100, total - len(items))
        if len(response[key]) != want:
            raise ValueError('incomplete %s API page' % key)
        for item in response[key]:
            item_id = _id(item.get('id'), '%s item ID' % key)
            if item_id in seen_ids:
                raise ValueError('duplicate %s API item ID' % key)
            seen_ids.add(item_id)
        items.extend(response[key])
        if len(items) == total:
            merged = {'total_count': total, key: items}
            _page(merged, key)
            return merged
    raise ValueError('too many %s API pages' % key)


def _git(root, *args):
    result = subprocess.run(['git', '-C', root] + list(args), stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, timeout=15)
    if result.returncode:
        raise ValueError('candidate checkout cannot supply %s from HEAD' % ' '.join(args))
    try:
        return result.stdout.decode('utf-8').strip()
    except UnicodeError:
        raise ValueError('candidate checkout has invalid UTF-8')


def verify_remote(root, candidate_sha, run_id, shipyard, fetch, now=None):
    """Bind a candidate HEAD and committed pin to one selected GitHub gate artifact.

    ``fetch(path, limit)`` returns bounded raw API bytes from the fixed repository.
    The production HTTPS transport is below; tests inject a byte-for-byte fake.
    The installed shipyard version is trusted caller input, not inferred here.
    """
    if not isinstance(candidate_sha, str) or not SHA.fullmatch(candidate_sha):
        raise ValueError('explicit candidate SHA must be 40 hex digits')
    sha = candidate_sha.lower()
    if _git(root, 'rev-parse', '--verify', 'HEAD') != sha:
        raise ValueError('candidate checkout HEAD differs from explicit candidate SHA')
    macfuse = _git(root, 'show', 'HEAD:components/macfuse/version')
    if not re.fullmatch(r'[A-Za-z0-9._-]+', macfuse):
        raise ValueError('candidate HEAD has no valid macFUSE pin')
    if not isinstance(shipyard, str) or not shipyard:
        raise ValueError('installed shipyard version is missing')
    repository = _json_response(fetch(REPO_PATH, MAX_PAGE_BYTES), MAX_PAGE_BYTES)
    if (not isinstance(repository, dict) or repository.get('full_name') != REPOSITORY or
            type(repository.get('id')) is not int or repository['id'] <= 0):
        raise ValueError('GitHub repository identity differs from fixed project')
    runs = _pages(fetch, REPO_PATH + '/actions/workflows/gate.yml/runs?head_sha=' + sha, 'workflow_runs')
    artifacts = _pages(fetch, REPO_PATH + '/actions/runs/%d/artifacts' % _id(run_id, 'selected run ID'), 'artifacts')
    selected = select(runs, artifacts, sha, run_id, repository['id'],
                      now if now is not None else datetime.datetime.now(datetime.timezone.utc))
    record = [a for a in artifacts['artifacts'] if a.get('name') == RECORD_NAME][0]
    zip_path = REPO_PATH + '/actions/artifacts/%d/zip' % selected['artifact_id']
    want_url = 'https://api.github.com/' + zip_path
    digest = record.get('digest')
    if (record.get('archive_download_url') != want_url or not isinstance(digest, str) or
            not re.fullmatch(r'sha256:[0-9a-f]{64}', digest)):
        raise ValueError('selected artifact URL or SHA-256 digest is missing or wrong')
    archive = fetch(zip_path, MAX_ARCHIVE_BYTES)
    if (not isinstance(archive, bytes) or not 0 < len(archive) <= MAX_ARCHIVE_BYTES or
            hashlib.sha256(archive).hexdigest() != digest[7:]):
        raise ValueError('selected artifact download does not match GitHub SHA-256 digest')
    verify_archive(archive, selected, shipyard, macfuse)
    return selected


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, request, fp, code, msg, headers, newurl):
        return None


def https_fetch(path, limit, token, opener=None):
    """Get one bounded GitHub API response; only an artifact ZIP may redirect once.

    Authorization is an unredirected header and the signed HTTPS URL gets a
    fresh request with no token. No API-provided arbitrary URL is fetched.
    """
    if (not isinstance(path, str) or not (path == REPO_PATH or path.startswith(REPO_PATH + '/')) or
            '..' in path.split('?')[0].split('/') or not isinstance(limit, int) or limit <= 0 or
            not isinstance(token, str) or not token):
        raise ValueError('invalid fixed-repository API request')
    opener = opener or urllib.request.build_opener(_NoRedirect())
    url = 'https://api.github.com/' + path
    request = urllib.request.Request(url, headers={'Accept': 'application/vnd.github+json'})
    request.add_unredirected_header('Authorization', 'Bearer ' + token)
    try:
        response = opener.open(request, timeout=45)
    except urllib.error.HTTPError as error:
        if error.code != 302 or not path.endswith('/zip'):
            raise ValueError('GitHub API request failed with HTTP %s' % error.code)
        location = error.headers.get('Location')
        target = urllib.parse.urlsplit(location or '')
        if (target.scheme != 'https' or not target.netloc or target.username or
                target.password or target.fragment):
            raise ValueError('artifact redirect is not one safe HTTPS URL')
        redirected = urllib.request.Request(location, headers={'Accept': 'application/zip'})
        try:
            response = opener.open(redirected, timeout=45)
        except urllib.error.HTTPError as again:
            raise ValueError('artifact redirect failed with HTTP %s' % again.code)
    except urllib.error.URLError as error:
        raise ValueError('GitHub API request failed: %s' % error.reason)
    try:
        with response:
            if urllib.parse.urlsplit(response.geturl()).scheme != 'https':
                raise ValueError('API response is not HTTPS')
            data = response.read(limit + 1)
    except (OSError, urllib.error.URLError) as error:
        raise ValueError('GitHub API response could not be read: %s' % error)
    if not isinstance(data, bytes) or not 0 < len(data) <= limit:
        raise ValueError('GitHub API response is empty or oversized')
    return data


def main(argv=None, fetch=None):
    parser = argparse.ArgumentParser(description='Verify one exact gate run artifact for a candidate checkout')
    parser.add_argument('--root', required=True)
    parser.add_argument('--sha', required=True, help='explicit release candidate SHA; must equal checkout HEAD')
    parser.add_argument('--run-id', required=True, type=int, help='selected gate.yml run; no fallback')
    parser.add_argument('--shipyard', required=True, help='trusted installed SHIPYARD_VERSION')
    args = parser.parse_args(argv)
    if fetch is None:
        token = os.environ.get('GH_TOKEN') or os.environ.get('GITHUB_TOKEN')
        if not token:
            print('gate-provenance.py: GH_TOKEN or GITHUB_TOKEN is required', file=sys.stderr)
            return 1
        fetch = lambda path, limit: https_fetch(path, limit, token)
    try:
        selected = verify_remote(args.root, args.sha, args.run_id, args.shipyard, fetch)
    except (ValueError, OSError, subprocess.TimeoutExpired) as error:
        print('gate-provenance.py: refused: %s' % error, file=sys.stderr)
        return 1
    print('gate artifact metadata and payload verified: run %d, artifact %d, SHA %s' %
          (selected['run_id'], selected['artifact_id'], selected['sha']))
    return 0


if __name__ == '__main__':
    sys.exit(main())
