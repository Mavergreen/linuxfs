#!/bin/sh
# platform: host-agnostic -- runs in Linux build; needs Python 3 and a writable /dev/shm on a separate filesystem
#   usage: fsmodel-readback-test.sh   checks exported model manifests against an independent tree and byte reader
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
python3 -B - "$ROOT/tests/lib/fsmodel.py" <<'PY'
from __future__ import print_function
import hashlib, json, os, shutil, subprocess, sys, tempfile
n = [0, 0]
def check(ok, label):
    n[0] += 1
    print('%s %d - %s' % ('ok' if ok else 'not ok', n[0], label))
    if not ok:
        n[1] = 1

if not (os.path.isdir('/dev/shm') and os.access('/dev/shm', os.W_OK) and
        os.stat('/dev/shm').st_dev != os.stat(tempfile.gettempdir()).st_dev):
    check(False, 'a writable /dev/shm on another filesystem is required for model readback tests')
    print('1..%d' % n[0])
    sys.exit(1)

scratch = tempfile.mkdtemp(prefix='fsmodel-run-export.')
exports = None
try:
    volume = os.path.join(scratch, 'volume')
    os.mkdir(volume)
    exports = tempfile.mkdtemp(prefix='fsmodel-export.', dir='/dev/shm')
    marker = os.path.join(scratch, 'remounted')
    devnull = open(os.devnull, 'wb')
    try:
        rc = subprocess.call([sys.executable, '-B', sys.argv[1], 'run', '--fs', 'ext4',
                              '--seed', '1', '--ops', '0', '--procs', '1',
                              '--remount', '/usr/bin/touch ' + marker,
                              '--manifest', exports, volume], stdout=devnull, stderr=devnull)
        files = os.listdir(exports)
        if rc == 0 and len(files) == 1:
            with open(os.path.join(exports, files[0])) as f:
                saved = json.load(f)
            retained = os.path.isdir(os.path.join(volume, saved.get('root', 'missing')))
        else:
            retained = False
        check(rc == 0 and retained and os.path.isfile(marker),
              'a seeded run exports only after its final remount and keeps the trial')
        before = set(os.listdir(exports))
        rc = subprocess.call([sys.executable, '-B', sys.argv[1], 'run', '--fs', 'ext4',
                              '--seed', '1', '--ops', '0', '--procs', '1',
                              '--manifest', exports, volume], stdout=devnull, stderr=devnull)
        check(rc == 2 and set(os.listdir(exports)) == before,
              'a manifest cannot claim a remount without a remount command')
        sibling = os.path.join(scratch, 'sibling')
        os.mkdir(sibling)
        rc = subprocess.call([sys.executable, '-B', sys.argv[1], 'run', '--fs', 'ext4',
                              '--seed', '1', '--ops', '0', '--procs', '1',
                              '--remount', '/usr/bin/true', '--manifest', sibling, volume],
                             stdout=devnull, stderr=devnull)
        check(rc == 2 and not os.listdir(sibling),
              'a sibling output folder on the same filesystem is refused')
        bare = os.path.join(scratch, 'bare')
        os.mkdir(bare)
        rc = subprocess.call([sys.executable, '-B', sys.argv[1], 'run', '--fs', 'ext4',
                              '--seed', '1', '--ops', '0', '--procs', '1', bare],
                             stdout=devnull, stderr=devnull)
        check(rc == 0 and not os.listdir(bare), 'without a manifest, a successful run still cleans its trial')
        inside = os.path.join(volume, 'inside')
        os.mkdir(inside)
        rc = subprocess.call([sys.executable, '-B', sys.argv[1], 'run', '--fs', 'ext4',
                              '--seed', '1', '--ops', '0', '--procs', '1',
                              '--manifest', inside, volume], stdout=devnull, stderr=devnull)
        check(rc == 2 and not os.listdir(inside), 'a manifest inside the tested volume is refused')
    finally:
        devnull.close()
finally:
    shutil.rmtree(scratch)
    if exports:
        shutil.rmtree(exports)

scratch = tempfile.mkdtemp(prefix='fsmodel-manifest.')
exports = None
try:
    volume = os.path.join(scratch, 'volume')
    os.mkdir(volume)
    exports = tempfile.mkdtemp(prefix='fsmodel-export.', dir='/dev/shm')
    ops = os.path.join(scratch, 'one.ops')
    with open(ops, 'w') as f:
        f.write('{"fs":"ext4","procs":1}\n[0,"put","f",16,17]\n')
    devnull = open(os.devnull, 'wb')
    marker = os.path.join(scratch, 'replay-remounted')
    try:
        rc = subprocess.call([sys.executable, '-B', sys.argv[1], 'replay', '--fs', 'ext4',
                              '--remount', '/usr/bin/touch ' + marker,
                              '--manifest', exports, volume, ops], stdout=devnull, stderr=devnull)
    finally:
        devnull.close()
    names = os.listdir(exports)
    if rc == 0 and len(names) == 1:
        with open(os.path.join(exports, names[0])) as f:
            saved = json.load(f)
        root = os.path.join(volume, saved.get('root', 'missing'))
        wanted = hashlib.sha256(b'000011 00000000\n').hexdigest()
        good = os.path.exists(marker) and saved.get('version') == 1 and saved.get('entries', {}).get('f') == {
            'kind': 'f', 'size': 16, 'sha256': wanted} and os.path.isfile(os.path.join(root, 'f'))
    else:
        good = False
    check(good, 'a checked replay exports the model bytes and keeps its matching folder')
    if good:
        checker = os.path.join(os.path.dirname(sys.argv[1]), 'fsmodel-readback.py')
        manifest = os.path.join(exports, names[0])
        def readback(path, mount=volume):
            devnull = open(os.devnull, 'wb')
            try:
                return subprocess.call(['python3', '-I', checker, path, mount],
                                       stdout=devnull, stderr=devnull)
            finally:
                devnull.close()
        check(readback(manifest) == 0, 'an independent read accepts the exported tree')
        file_path = os.path.join(root, 'f')
        with open(file_path, 'r+b') as f:
            f.write(b'X')
        check(readback(manifest) == 1, 'an independent read rejects changed bytes')
        with open(file_path, 'r+b') as f:
            f.write(b'0')
        extra = os.path.join(root, 'extra')
        with open(extra, 'wb') as f:
            f.write(b'x')
        check(readback(manifest) == 1, 'an independent read rejects an extra name')
        os.unlink(extra)
        os.rename(file_path, extra)
        check(readback(manifest) == 1, 'an independent read rejects a missing name')
        os.rename(extra, file_path)
        backup = os.path.join(scratch, 'backup')
        os.rename(file_path, backup)
        os.symlink(backup, file_path)
        check(readback(manifest) == 1, 'a symlink cannot substitute for a file with the right bytes')

        holes = os.path.join(volume, 'holes')
        os.mkdir(holes)
        with open(os.path.join(holes, 'sparse'), 'wb') as f:
            f.seek(4096)
            f.write(b'A')
        hole_manifest = os.path.join(exports, 'hole.json')
        with open(hole_manifest, 'w') as f:
            json.dump({'version': 1, 'root': 'holes', 'entries': {'sparse': {
                'kind': 'f', 'size': 4097,
                'sha256': hashlib.sha256(b'\0' * 4096 + b'A').hexdigest()}}}, f)
        check(readback(hole_manifest) == 0, 'an independent read checks a sparse hole as zeros')
        with open(os.path.join(holes, 'sparse'), 'r+b') as f:
            f.seek(123)
            f.write(b'X')
        check(readback(hole_manifest) == 1, 'an independent read rejects a nonzero sparse hole')

        norm_mount = tempfile.mkdtemp(prefix='fsmodel-norm.', dir='/dev/shm')
        try:
            os.mkdir(os.path.join(norm_mount, 'norm'))
            composed, decomposed = u'Caf\u00e9', u'Cafe\u0301'
            with open(os.path.join(norm_mount, 'norm', decomposed), 'wb') as f:
                f.write(b'Z')
            os.symlink(decomposed, os.path.join(norm_mount, 'norm', 'link'))
            norm_manifest = os.path.join(exports, 'norm.json')
            with open(norm_manifest, 'w') as f:
                json.dump({'version': 1, 'root': 'norm', 'entries': {
                    composed: {'kind': 'f', 'size': 1, 'sha256': hashlib.sha256(b'Z').hexdigest()},
                    'link': {'kind': 'l', 'target': composed}}}, f)
            check(readback(norm_manifest, norm_mount) == 0,
                  'the independent read sees NFC names and symlink targets as the worker does')
            with open(os.path.join(norm_mount, 'norm', composed), 'wb') as f:
                f.write(b'Z')
            check(readback(norm_manifest, norm_mount) == 1,
                  'two raw names that normalize to one name are a collision, not one match')
        finally:
            shutil.rmtree(norm_mount)
    else:
        for label in ('an independent read accepts the exported tree',
                      'an independent read rejects changed bytes',
                      'an independent read rejects an extra name',
                      'an independent read rejects a missing name',
                      'a symlink cannot substitute for a file with the right bytes',
                      'an independent read checks a sparse hole as zeros',
                      'an independent read rejects a nonzero sparse hole',
                      'the independent read sees NFC names and symlink targets as the worker does',
                      'two raw names that normalize to one name are a collision, not one match'):
            check(False, label)
finally:
    shutil.rmtree(scratch)
    if exports:
        shutil.rmtree(exports)

# The Linux producer and both readers must agree on the mount identity's
# image name; otherwise a detached image can be silently left out of a pair.
bundle = os.path.join(os.path.dirname(sys.argv[1]), 'model-bundle.py')
scratch = tempfile.mkdtemp(prefix='fsmodel-bundle.')
try:
    pair = os.path.join(scratch, 'manifests', 'linux-ext4')
    os.makedirs(pair)
    manifest = os.path.join(pair, 'trial.json')
    with open(manifest, 'w') as f:
        f.write('{"version":1,"root":"trial","entries":{}}')
    legacy = os.path.join(scratch, 'ext4.img.gz')
    with open(legacy, 'wb') as f:
        f.write(b'image')
    def bundle_call(*args):
        return subprocess.call([sys.executable, '-I', bundle] + list(args),
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    check(bundle_call('write', scratch, 'ext4') == 1,
          'a bare filesystem image name cannot stand in for the Linux mount identity')
    os.rename(legacy, os.path.join(scratch, 'linux-ext4.img.gz'))
    check(bundle_call('write', scratch, 'ext4') == 0 and
          bundle_call('check', scratch, 'ext4') == 0,
          'the Linux producer and bundle reader use the same mount identity')
    os.unlink(manifest)
    check(bundle_call('check', scratch, 'ext4') == 1,
          'a missing manifest invalidates the exact image bundle')
finally:
    shutil.rmtree(scratch)
print('1..%d' % n[0])
sys.exit(n[1])
PY
