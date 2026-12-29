#!/bin/sh
# platform: macOS-only -- E5's acceptance rules, with mocked operations and no mounted volume
set -u
[ "$(uname -s)" = Darwin ] || exit 77
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PY=$(command -v python2.7 || command -v python) || exit 77
"$PY" -B - "$ROOT/tests/lib/mac-metadata.py" <<'PY'
import imp, os, sys, tempfile
from StringIO import StringIO

m = imp.load_source('metadata', sys.argv[1])
n = [0, 0]
def check(label, good):
    n[0] += 1
    print('%s %d - %s' % ('ok' if good else 'not ok', n[0], label))
    if not good:
        n[1] = 1

fd, path = tempfile.mkstemp(prefix='metadata-oracle.')
try:
    os.write(fd, 'ext4 | silent copied mode | exit 0, source kept, copy: without mode | silent: Finder says nothing\n')
    os.close(fd)
    try:
        m.table(path, 'ext4')
    except SystemExit:
        rejected = True
    else:
        rejected = False
    check('silent exit-zero metadata loss cannot be an allowed difference', rejected)
finally:
    os.unlink(path)

original_rows, original_result = m.ROWS, m.result
m.ROWS = [('mock copy', lambda d, s: None, None)]
m.result = lambda fn, d, scratch: 'all of it' if d == 'hfs' else 'exit 0, source kept, copy: without mode'
out, sys.stdout = sys.stdout, StringIO()
try:
    rc = m.main(['--apple=apple', 'hfs', 'volume', '/dev/null', 'vfat'])
finally:
    sys.stdout = out
m.ROWS, m.result = original_rows, original_result
check('native FAT behavior cannot excuse silent metadata loss', rc == 1)

original_fill, original_copied = m.fill, m.copied
m.fill = lambda d, n: None
try:
    bad = []
    for said in ('exit -9, source kept, copy: without fork',
                 'exit 1, says "No space left", source kept, copy: without fork'):
        m.copied = lambda *a, **k: said
        m.full_row('probe')
        bad.append(m.ROWS[-1][1]('volume', 'source') != m.FULL)
    m.copied = lambda *a, **k: 'exit 1, says "No space left", source kept, copy: nothing there'
    m.full_row('probe')
    good = m.ROWS[-1][1]('volume', 'source') == m.FULL
finally:
    m.fill, m.copied = original_fill, original_copied
check('a crash or partial destination is not a clean full-disk refusal', all(bad) and good)

scratch = tempfile.mkdtemp(prefix='metadata-loss.')
try:
    source, dest = os.path.join(scratch, 'source'), os.path.join(scratch, 'dest')
    os.mkdir(source); os.mkdir(dest)
    with open(os.path.join(source, 'f'), 'w') as f:
        f.write('data')
    original_have, original_lacks, original_run = m.have, m.lacks, m.run
    m.have = lambda *a: [('mode', '04755')]
    m.lacks = lambda *a: ['mode']
    def move(argv, *dirs):
        os.rename(os.path.join(source, 'f'), os.path.join(dest, 'f'))
        return 0, 'exit 0, says "Permission denied"'
    m.run = move
    try:
        lost = m.copied('mv', source, dest, make=lambda f: None)
    finally:
        m.have, m.lacks, m.run = original_have, original_lacks, original_run
    check('a move that deletes source and loses mode is destructive', lost.startswith('DESTROYED'))
finally:
    import shutil
    shutil.rmtree(scratch)
print('1..%d' % n[0])
sys.exit(n[1])
PY
