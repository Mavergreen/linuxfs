#!/bin/sh
# platform: host-agnostic -- isolated E3 workload and E2 reader fixtures
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/fault-workload-test.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT HUP INT TERM
mkdir "$T/mount" "$T/evidence"

python3 -B "$ROOT/tests/lib/fault-workload.py" prepare "$T/mount" "$T/evidence"
python3 -B "$ROOT/tests/lib/fsmodel-readback.py" "$T/evidence/safe.json" "$T/mount" > "$T/before.log"
echo 'ok 1 - E2 independent reader accepts the fsynced pre-fault tree'

if python3 -B "$ROOT/tests/lib/fault-workload.py" exercise "$T/mount" "$T/arm" "$T/evidence" read "$T/fault.log" 999; then
  echo 'not ok 2 - a silent target success was accepted without a selected fault'
  exit 1
fi
python3 -I - "$T/evidence/outcome.json" <<'PY'
import hashlib, json, sys
with open(sys.argv[1]) as f:
    result = json.load(f)
assert result['visible_error'] is False
assert result['target']['error'] is None
from pathlib import Path
source = Path(sys.argv[1]).parent.parent / 'mount' / 'work' / 'target'
assert result['target']['sha256'] == hashlib.sha256(source.read_bytes()).hexdigest()
assert result['post']['error'] is None
PY
echo 'ok 2 - a target and next fsync without an error cannot claim fault visibility'

python3 -B "$ROOT/tests/lib/fsmodel-readback.py" "$T/evidence/safe.json" "$T/mount" > "$T/after.log"
python3 -B "$ROOT/tests/lib/fsmodel-readback.py" "$T/evidence/after.json" "$T/mount" > "$T/post.log"
printf 'damage' > "$T/mount/safe/pre"
if python3 -B "$ROOT/tests/lib/fsmodel-readback.py" "$T/evidence/safe.json" "$T/mount" > "$T/damaged.log"; then
  echo 'not ok 3 - independent readback accepted a damaged survivor'
  exit 1
fi
echo 'ok 3 - E2 independent reader refuses damaged pre-fault content'
python3 -I - "$ROOT/tests/lib/fault-sweep-ext4.py" "$T/evidence" <<'PY'
import importlib.util, pathlib, sys
spec = importlib.util.spec_from_file_location('fault_sweep', sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
folder = pathlib.Path(sys.argv[2])
safe = folder / 'safe.json'
safe.rename(folder / 'saved-safe.json')
try:
    module.required_manifests(folder)
except ValueError as error:
    assert 'safe.json' in str(error)
else:
    raise AssertionError('a trial without pre-fault manifest was accepted')
PY
echo 'ok 4 - a trial without the pre-fault survivor manifest fails closed'
python3 -I - "$ROOT/tests/lib/fault-workload.py" <<'PY'
import importlib.util, os, sys
sys.path.insert(0, os.path.dirname(sys.argv[1]))
spec = importlib.util.spec_from_file_location('fault_workload', sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
outcome = {'operation': 'flush', 'target': {'stage': None, 'error': None, 'done': 4096},
           'followup': [['open', 'ok', None], ['fsync', 'ok', None], ['close', 'ok', None]],
           'post': {'stage': 'fsync', 'error': 'EIO', 'done': 4096},
           'fault_calls': {'after_target': 1, 'after_followup': 2, 'after_post': 3}}
assert module.visible(outcome, 3), 'a fault in post fsync was missed'
assert not module.visible(outcome, 1), 'unrelated later post EIO excused a silent target fault'
outcome['operation'] = 'read'
outcome['followup'][1] = ['fsync', 'err', 'EIO']
assert not module.visible(outcome, 1), 'a later fsync EIO excused a silent read fault'
PY
echo 'ok 5 - visibility requires the selected call phase and read errors stay local'
python3 -I - "$ROOT/tests/lib/fault-sweep-ext4.py" <<'PY'
import importlib.util, pathlib, sys
spec = importlib.util.spec_from_file_location('fault_sweep_exit', sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
image = pathlib.Path('/tmp/fault-exit-fixture.img')
named = ("lklfuse: %s: not all that was changed is on the disk: "
         "check the volume, and save again what was saved last\n" % image).encode()
assert module.clean_exit(0, True, True, b'', image)
assert module.clean_exit(1, True, True, named, image)
assert not module.clean_exit(1, True, True, b'unrelated daemon error\n', image)
assert not module.clean_exit(1, False, True, named, image)
assert not module.clean_exit(-11, True, True, named, image)
PY
echo 'ok 6 - only a clean, named post-unmount warning may explain daemon exit 1'
python3 -I - "$ROOT/tests/lib/fault-sweep-ext4.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location('fault_sweep_outcome', sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
post = {'stage': None, 'error': None, 'done': 4096}
wrong = {'operation': 'read', 'target': {'error': None, 'bytes_match': False,
         'sha256': 'wrong', 'expected_sha256': 'expected'}, 'post': post, 'visible_error': True}
assert 'wrong bytes' in module.outcome_error(wrong)
silent = {'operation': 'read', 'target': {'error': None, 'bytes_match': True},
          'post': post, 'visible_error': False}
assert 'no injected error' in module.outcome_error(silent)
good = {'operation': 'read', 'target': {'error': None, 'bytes_match': True},
        'post': post, 'visible_error': True}
assert module.outcome_error(good) is None
PY
echo 'ok 7 - a successful read with wrong bytes is red even if a later error appears'
python3 -I - "$ROOT/tests/lib/fault-sweep-ext4.py" "$T/evidence" <<'PY'
import importlib.util, json, pathlib, sys
spec = importlib.util.spec_from_file_location('fault_sweep_retry', sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
out = pathlib.Path(sys.argv[2])
record = {'operation': 'read', 'target': {'error': None, 'bytes_match': True,
          'done': 4096, 'sha256': 'correct', 'expected_sha256': 'correct'},
          'post': {'stage': None, 'error': None, 'done': 4096},
          'visible_error': False, 'fault_calls': {'after_target': 4}}
detail = out / 'read-detail.log'
detail.write_text('1 read 8162304 1024 1024 0\n2 read 8210432 1024 1024 0\n'
                  '3 read 9442304 4096 -1 5\n4 read 9442304 4096 -1 5\n')
assert module.outcome_error(record, detail, 3), 'persistent EIO was accepted'
detail.write_text('1 read 8162304 1024 1024 0\n2 read 8210432 1024 1024 0\n'
                  '3 read 9442304 4096 -1 5\n4 read 9442304 4096 4096 0\n')
assert module.outcome_error(record, detail, 3) is None
poisoned = dict(record, target={'error': None, 'bytes_match': False,
                                'sha256': 'poison', 'expected_sha256': 'correct'})
assert 'wrong bytes' in module.outcome_error(poisoned, detail, 3)
detail.write_text('1 read 8162304 1024 1024 0\n2 read 8210432 1024 1024 0\n'
                  '3 read 9442304 4096 -1 5\n4 read 9446400 4096 4096 0\n')
assert module.outcome_error(record, detail, 3), 'unrelated read was accepted as retry'
PY
echo 'ok 8 - only correct bytes after an immediate same-span retry recover a read fault'
python3 -I - "$ROOT/tests/lib/fault-sweep-ext4.py" "$T/evidence" <<'PY'
import importlib.util, pathlib, sys
spec = importlib.util.spec_from_file_location('fault_sweep_all', sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
log = pathlib.Path(sys.argv[2]) / 'all-fault.log'
log.write_text('1 read NO_FAULT\n2 read NO_FAULT\n3 read NO_FAULT\n')
assert module.no_fault_count(log, 'read') == 3
for invalid in ('', '1 read NO_FAULT\n3 read NO_FAULT\n',
                '1 read NO_FAULT\n2 read EIO\n', '1 write NO_FAULT\n'):
    log.write_text(invalid)
    try:
        module.no_fault_count(log, 'read')
    except ValueError:
        pass
    else:
        raise AssertionError('invalid all-N preflight was accepted: %r' % invalid)
PY
echo 'ok 9 - all-N preflight requires a complete ordered no-fault trace'
python3 -I - "$ROOT/tests/lib/fault-sweep-ext4.py" "$T/evidence" <<'PY'
import importlib.util, pathlib, sys
spec = importlib.util.spec_from_file_location('fault_sweep_preflight', sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
folder = pathlib.Path(sys.argv[2])
(folder / 'safe.json').write_text('{}')
record = {'operation': 'read', 'visible_error': False,
          'target': {'stage': None, 'error': None, 'done': 4096,
                     'sha256': 'same', 'expected_sha256': 'same', 'bytes_match': True},
          'followup': [['open', 'ok', None], ['fsync', 'ok', None], ['close', 'ok', None]],
          'post': {'stage': None, 'error': None, 'done': 4096},
          'fault_calls': {'after_target': 1, 'after_followup': 1, 'after_post': 3}}
module.validate_preflight(record, 3, folder)
for change in ('missing-after', 'missing-followup', 'wrong-phase'):
    changed = dict(record)
    if change == 'missing-after':
        (folder / 'after.json').rename(folder / 'saved-after.json')
    elif change == 'missing-followup':
        changed['followup'] = []
    else:
        changed['fault_calls'] = {'after_target': 4, 'after_followup': 4, 'after_post': 3}
    try:
        module.validate_preflight(changed, 3, folder)
    except (ValueError, RuntimeError):
        pass
    else:
        raise AssertionError('unsafe all-N preflight passed: ' + change)
    if change == 'missing-after':
        (folder / 'saved-after.json').rename(folder / 'after.json')
PY
echo 'ok 10 - all-N preflight refuses missing post survivor and incomplete phase evidence'
python3 -I - "$ROOT/tests/lib/fault-log.py" "$T/evidence" <<'PY'
import importlib.util, pathlib, sys
spec = importlib.util.spec_from_file_location('fault_log_unreached', sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
log = pathlib.Path(sys.argv[2]) / 'all-unreached.log'
log.write_text('1 read NO_FAULT\n2 read NO_FAULT\n3 read NO_FAULT\n')
try:
    module.verify(log, 'read', 4, 'EIO')
except ValueError as error:
    assert 'never reached' in str(error)
else:
    raise AssertionError('a selected N beyond the actual trial calls passed')
PY
echo 'ok 11 - observed-N diagnostic rejects a selected call not reached by its trial'
python3 -I - "$ROOT/tests/lib/fault-sweep-ext4.py" "$T/evidence" <<'PY'
import importlib.util, pathlib, sys
spec = importlib.util.spec_from_file_location('fault_sweep_post', sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
folder = pathlib.Path(sys.argv[2])
after = folder / 'after.json'
after.rename(folder / 'saved-after.json')
try:
    module.required_manifests(folder, require_after=True)
except ValueError as error:
    assert 'after.json' in str(error)
else:
    raise AssertionError('a successful post write without its native manifest passed')
(folder / 'saved-after.json').rename(after)
assert [item.name for item in module.required_manifests(folder, require_after=True)] == ['safe.json', 'after.json']
PY
echo 'ok 12 - successful post write requires native after manifest'
python3 -I - "$ROOT/tests/lib/fault-sweep-ext4.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location('fault_sweep_exit_status', sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
assert module.workload_exit_error(0, {'visible_error': True}) is None
assert module.workload_exit_error(1, {'visible_error': False}) is None
assert module.workload_exit_error(0, {'visible_error': False})
assert module.workload_exit_error(1, {'visible_error': True})
assert module.workload_exit_error(None, {'visible_error': False})
PY
echo 'ok 13 - workload exit status must agree with recorded visibility'
python3 -I - "$ROOT/tests/lib/fault-sweep-ext4.py" "$T/evidence" <<'PY'
import importlib.util, pathlib, sys
spec = importlib.util.spec_from_file_location('fault_sweep_checker', sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
folder = pathlib.Path(sys.argv[2])
module.digest = lambda image: 'unchanged'
calls = []
checker = b'Free inodes count wrong (30719, counted=32750).\nFix? no\n'

def fake_run(args, timeout=30, log=None, **kwargs):
    calls.append(args[0])
    if args[0] == 'e2fsck' and '-fn' in args:
        assert kwargs.get('env', {}).get('LC_ALL') == 'C', 'checker locale was not fixed'
    if log is not None:
        pathlib.Path(log).write_bytes(checker if args[0] == 'e2fsck' and '-fn' in args else b'clean\n')
    return b''

module.run = fake_run
try:
    module.native_check(folder / 'image.img', folder / 'native', folder, folder)
except RuntimeError as error:
    assert 'e2fsck' in str(error)
else:
    raise AssertionError('e2fsck diagnostic with exit 0 was accepted')
assert 'mount' not in calls, 'native mount proceeded after checker found damage'
calls.clear()
checker = b'Pass 1: Checking inodes, blocks, and sizes\nclean image: 18/32768 files\n'
module.native_check(folder / 'image.img', folder / 'native', folder, folder)
assert 'mount' in calls and 'umount' in calls, 'clean checker did not reach native readback'
PY
echo 'ok 14 - e2fsck diagnostic with exit 0 is red before native readback'
python3 -I - "$ROOT/tests/lib/fault-sweep-ext4.py" <<'PY'
import importlib.util, pathlib, sys
spec = importlib.util.spec_from_file_location('fault_sweep_daemon', sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
image = pathlib.Path('/work/fault-image.img')
warning = ('lklfuse: %s: not all that was changed is on the disk: '
           'check the volume, and save again what was saved last' % image).encode()
assert module.clean_exit(0, True, True, b'normal boot\n', image)
assert module.clean_exit(1, True, True, warning + b'\n', image)
for code, log in ((0, b'KASAN: invalid access\n'),
                  (0, b'BUG: kernel failure\n'),
                  (1, warning + b'\nBUG: kernel failure\n'),
                  (1, b'UBSAN: invalid shift\n' + warning + b'\n')):
    assert not module.clean_exit(code, True, True, log, image), (code, log)
PY
echo 'ok 15 - a fatal daemon report cannot hide behind clean exit or flush warning'
echo '1..15'
