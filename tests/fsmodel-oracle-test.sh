#!/bin/sh
# platform: host-agnostic -- focused E2 oracle checks, no mounted filesystem
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PY=$(command -v python2.7 || command -v python3) || exit 77
"$PY" -B - "$ROOT/tests/lib/fsmodel.py" <<'PY'
from __future__ import print_function
import errno, hashlib, os, shutil, sys, tempfile
if sys.version_info[0] == 2:
    import imp
    m = imp.load_source('fsmodel', sys.argv[1])
else:
    import importlib.util
    spec = importlib.util.spec_from_file_location('fsmodel', sys.argv[1])
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
n = [0, 0]
def check(ok, label):
    n[0] += 1
    print('%s %d - %s' % ('ok' if ok else 'not ok', n[0], label))
    if not ok:
        n[1] = 1

full = m.Full.__new__(m.Full)
full.files = {u'f': ([4096, 4096], [(0, 4096, [11])])}
full.refused = {}
full.io_refused = 0
full.wrote(('big', u'f', 'old', 0, 4096, 12, True), ('ok', ('fsync', 'ENOSPC', 4096)))
scratch = tempfile.mkdtemp(prefix='fsmodel-oracle.')
try:
    with open(os.path.join(scratch, 'f'), 'wb') as f:
        f.write(b'\0' * 4096)
    worker = m.Worker(scratch, None, 'user.')
    result = worker.do_same(u'f', full.files[u'f'][0], full.files[u'f'][1], False)
    check(result is not None, 'failed overwrite cannot turn saved bytes into zeros')
finally:
    shutil.rmtree(scratch)

model = m.Model(m.CAPS['ext4'], 'fuse-hidden')
try:
    model.compare([(u'.fuse_hidden123', {'kind': 'f'})])
except m.Wrong:
    leaked = False
else:
    leaked = True
check(not leaked, 'a hidden file left after remount cannot disappear from the census')

full.files = {u'f': ([4096, 4096], [(0, 2048, [11]), (2048, 4096, [22])])}
full.wrote(('big', u'f', 'old', 0, 4096, 12, True), ('ok', ('fsync', 'ENOSPC', 4096)))
parts = full.files[u'f'][1]
check(parts == [(0, 2048, [12, 11]), (2048, 4096, [12, 22])],
      'failed overwrite keeps each old byte range separate')

full.files = {u'f': ([4096, 4096], [(0, 4096, [11])])}
full.wrote(('big', u'f', 'old', 0, 4096, 12, True), ('ok', ('open', 'ENOSPC', 0)))
check(full.files[u'f'][1] == [(0, 4096, [11])],
      'refused open cannot change an existing file')

full.files = {u'f': ([4096, 4096], [(0, 4096, [11])])}
full.wrote(('big', u'f', 'old', 0, 4096, 12, True), ('ok', ('write', 'ENOSPC', 2048)))
check(full.files[u'f'][1] == [(0, 2048, [12, 11]), (2048, 4096, [11])],
      'failed partial write permits old bytes only where accepted')

full.files = {u'f': ([4096, 4096], [(0, 4096, [11])])}
full.wrote(('big', u'f', 'old', 0, 4096, 12, True), ('ok', ('close', 'ENOSPC', 4096)))
check(full.files[u'f'][1] == [(0, 4096, [12])],
      'failed close cannot erase bytes already acknowledged by fsync')

full.files = {}
full.wrote(('big', u'new', 'new', 4096, 4096, 12, True), ('ok', ('write', 'ENOSPC', 0)))
check(full.files[u'new'] == ([0, 0], []),
      'a failed write beyond EOF does not promise an unwritten hole')

full.files = {}
full.wrote(('big', u'new', 'new', 4096, 4096, 12, True), ('ok', (None, None, 4096)))
scratch = tempfile.mkdtemp(prefix='fsmodel-hole.')
try:
    with open(os.path.join(scratch, 'new'), 'wb') as f:
        f.write(b'X' * 4096 + m.filler(12, 4096, 4096))
    worker = m.Worker(scratch, None, 'user.')
    result = worker.do_same(u'new', full.files[u'new'][0], full.files[u'new'][1], False)
    check(result is not None, 'a new file cannot contain nonzero bytes in an unwritten hole')
finally:
    shutil.rmtree(scratch)

node = m.Node('f')
model.handles[0, 'h'] = (node, 'r')
model.hidden_dirs[node.id] = model.root.id
model.hiding.update((node.id, model.root.id))
try:
    model.compare([(u'.fuse_hidden-stale', {'kind': 'f', 'ino': 456})])
except m.Wrong:
    stale = False
else:
    stale = True
check(not stale, 'a stale hidden file cannot vanish from the tree census')
known = {'kind': 'f', 'size': 0, 'sha1': hashlib.sha1(b'').hexdigest()}
try:
    model.compare([(u'.fuse_hidden-live', known)])
except m.Wrong:
    matching = False
else:
    matching = True
check(not matching, 'even a live hidden file fails the exact tree census')
plan = m.Plan()
model.p_list(plan, 0, u'')
try:
    plan.check([u'.fuse_hidden-stale'], {})
except m.Wrong:
    stale_listed = False
else:
    stale_listed = True
check(not stale_listed, 'a directory listing cannot hide a stale hidden name')
model.handles.clear()

failed = m.Plan()
failed.errors.add('EEXIST')
failed.keys.append((('n', model.root.id, u'ghost'), ('w',)))
listed_plan = m.Plan()
model.p_list(listed_plan, 0, u'')
class Answers(object):
    def together(self, ops):
        return [('err', 'EEXIST'), ('ok', [u'ghost'])]
run = m.Run.__new__(m.Run)
run.waiting = [(0, ('mkdir', u'ghost'), failed), (1, ('list', u''), listed_plan)]
run.keys = {('n', model.root.id, u'ghost'): [('w',)]}
run.crew = Answers()
run.counts = {}
try:
    run.flush()
except m.Wrong:
    failed_name = False
else:
    failed_name = True
check(not failed_name, 'a failed concurrent name change cannot excuse a ghost listing')

scratch = tempfile.mkdtemp(prefix='fsmodel-replay.')
try:
    opt = m.Options()
    opt.dir, opt.out, opt.procs, opt.limit = scratch, scratch, 1, 10
    marker = os.path.join(scratch, 'remounted')
    opt.remount = '/usr/bin/touch ' + marker
    fault = m.play(opt, u'probe', 1, [])
    check(fault is None and os.path.exists(marker), 'a replay finishes with an actual remount')
finally:
    shutil.rmtree(scratch)

class SyncCrew(object):
    def together(self, ops):
        return [('ok', None)]

def only_room_error(stage):
    trial = m.Full.__new__(m.Full)
    trial.files = {u'f': ([0, 0], [])}
    trial.refused, trial.io_refused, trial.n = {}, 0, 1
    trial.crew = SyncCrew()
    trial.fill = lambda: trial.wrote(('big', u'f', 'old', 0, 4096, 12, stage == 'fsync'),
                                      ('ok', (stage, 'ENOSPC', 0 if stage in ('open', 'seek', 'write') else 4096)))
    trial.check = lambda when: None
    trial.remount = lambda when: None
    trial.work = lambda: None
    trial.empty = lambda: None
    try:
        trial.run()
    except m.Wrong:
        return False
    return True

check(not only_room_error('open'), 'open-only ENOSPC cannot prove write or sync pressure')
check(not only_room_error('seek'), 'seek-only ENOSPC cannot prove write or sync pressure')
check(only_room_error('write'), 'write ENOSPC proves full-volume I/O pressure')
check(only_room_error('fsync'), 'fsync ENOSPC proves full-volume I/O pressure')
check(only_room_error('close'), 'close ENOSPC proves full-volume I/O pressure')

full.files = {u'f': ([4096, 4096], [(0, 4096, [11])])}
full.wrote(('big', u'f', 'old', 0, 4096, 12, True), ('ok', ('seek', 'ENOSPC', 0)))
check(full.files[u'f'] == ([4096, 4096], [(0, 4096, [11])]),
      'failed seek cannot change or excuse bytes of an existing file')
full.files = {}
full.wrote(('big', u'new', 'new', 0, 4096, 12, True), ('ok', ('seek', 'ENOSPC', 0)))
check(full.files[u'new'] == ([0, 0], []), 'failed seek after creating a file leaves it empty')

scratch = tempfile.mkdtemp(prefix='fsmodel-seek.')
saved_lseek = m.os.lseek
def no_seek(*args):
    raise OSError(errno.ENOSPC, 'no room at seek')
try:
    worker = m.Worker(scratch, None, 'user.')
    m.os.lseek = no_seek
    stage, err, done = worker.do_big(u'new', 'new', 0, 4096, 12, True)
    check((stage, err, done) == ('seek', 'ENOSPC', 0),
          'worker labels a failed seek before any write')
finally:
    m.os.lseek = saved_lseek
    shutil.rmtree(scratch)

print('1..%d' % n[0])
sys.exit(n[1])
PY
