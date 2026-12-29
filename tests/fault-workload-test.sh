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
wrong = {'operation': 'read', 'target': {'error': None, 'bytes_match': False,
         'sha256': 'wrong', 'expected_sha256': 'expected'}, 'visible_error': True}
assert 'wrong bytes' in module.outcome_error(wrong)
silent = {'operation': 'read', 'target': {'error': None, 'bytes_match': True},
          'visible_error': False}
assert 'no injected error' in module.outcome_error(silent)
good = {'operation': 'read', 'target': {'error': None, 'bytes_match': True},
        'visible_error': True}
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
echo '1..8'
