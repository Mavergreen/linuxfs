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

names = [name for name, fn, when in m.ROWS]
check('xattr boundary and many-name parity rows exist', all(name in names for name in
      ('xattr of 4096 bytes', 'xattr of 65536 bytes', '32 xattrs on one file, then remove half')))

pair = [fn for name, fn, when in m.ROWS if name == 'NFC and NFD name pair']
check('NFC and NFD pair is an E5 parity row', len(pair) == 1)
if pair:
    control = tempfile.mkdtemp(prefix='metadata-norm-control.')
    volume = tempfile.mkdtemp(prefix='metadata-norm-volume.')
    old_rows, old_read = m.ROWS, m.name_read
    try:
        m.ROWS = [('NFC and NFD name pair', pair[0], None)]
        def silently_change_alias(path):
            if path.startswith(volume + '/') and path.endswith('cafe\xcc\x81'):
                return 'changed'
            return old_read(path)
        m.name_read = silently_change_alias
        out, sys.stdout = sys.stdout, StringIO()
        try:
            rc = m.main([control, volume, '/dev/null', 'ext4'])
            said = sys.stdout.getvalue()
        finally:
            sys.stdout = out
        check('silent normalization lookup change makes parity red', rc == 1 and
              'not ok 1 - ext4: NFC and NFD name pair' in said)
    finally:
        m.ROWS, m.name_read = old_rows, old_read
        import shutil
        shutil.rmtree(control); shutil.rmtree(volume)

case_pair = [fn for name, fn, when in m.ROWS if name == 'ASCII case-variant name pair']
check('ASCII case-variant pair is an E5 parity row', len(case_pair) == 1)
if case_pair:
    control = tempfile.mkdtemp(prefix='metadata-case-control.')
    volume = tempfile.mkdtemp(prefix='metadata-case-volume.')
    old_rows, old_read = m.ROWS, m.name_read
    try:
        m.ROWS = [('ASCII case-variant name pair', case_pair[0], None)]
        def silently_change_case_alias(path):
            if path.startswith(volume + '/') and path.endswith('/casefile'):
                return 'changed'
            return old_read(path)
        m.name_read = silently_change_case_alias
        out, sys.stdout = sys.stdout, StringIO()
        try:
            rc = m.main([control, volume, '/dev/null', 'ext4'])
            said = sys.stdout.getvalue()
        finally:
            sys.stdout = out
        check('silent case-variant lookup change makes parity red', rc == 1 and
              'not ok 1 - ext4: ASCII case-variant name pair' in said)
    finally:
        m.ROWS, m.name_read = old_rows, old_read
        import shutil
        shutil.rmtree(control); shutil.rmtree(volume)

fractional = [fn for name, fn, when in m.ROWS if name == 'fractional atime and mtime']
check('fractional atime and mtime is an E5 parity row', len(fractional) == 1)
if fractional:
    control = tempfile.mkdtemp(prefix='metadata-time-control.')
    volume = tempfile.mkdtemp(prefix='metadata-time-volume.')
    old_rows, old_utime = m.ROWS, os.utime
    try:
        m.ROWS = [('fractional atime and mtime', fractional[0], None)]
        def silently_shift_mtime(path, times):
            if path.startswith(volume + '/'):
                times = (times[0], times[1] + 1)
            return old_utime(path, times)
        m.os.utime = silently_shift_mtime
        out, sys.stdout = sys.stdout, StringIO()
        try:
            rc = m.main([control, volume, '/dev/null', 'ext4'])
            said = sys.stdout.getvalue()
        finally:
            sys.stdout = out
        check('silent mtime shift makes fractional parity red', rc == 1 and
              'not ok 1 - ext4: fractional atime and mtime' in said)
    finally:
        m.ROWS, m.os.utime = old_rows, old_utime
        import shutil
        shutil.rmtree(control); shutil.rmtree(volume)
    control = tempfile.mkdtemp(prefix='metadata-fine-control.')
    volume = tempfile.mkdtemp(prefix='metadata-fine-volume.')
    old_rows, old_stat = m.ROWS, os.stat
    try:
        m.ROWS = [('fractional atime and mtime', fractional[0], None)]
        class FineShift(object):
            def __init__(self, actual):
                self.actual = actual
            def __getattr__(self, name):
                if name == 'st_mtime':
                    return self.actual.st_mtime + 0.0001
                return getattr(self.actual, name)
        def subtly_wrong_stat(path):
            actual = old_stat(path)
            return FineShift(actual) if path.startswith(volume + '/') else actual
        m.os.stat = subtly_wrong_stat
        out, sys.stdout = sys.stdout, StringIO()
        try:
            rc = m.main([control, volume, '/dev/null', 'ext4'])
            said = sys.stdout.getvalue()
        finally:
            sys.stdout = out
        check('sub-millisecond mtime difference makes parity red', rc == 1 and
              'not ok 1 - ext4: fractional atime and mtime' in said)
    finally:
        m.ROWS, m.os.stat = old_rows, old_stat
        import shutil
        shutil.rmtree(control); shutil.rmtree(volume)

post2038 = [fn for name, fn, when in m.ROWS if name == 'atime and mtime after signed 2038 limit']
check('post-2038 atime and mtime is an E5 parity row', len(post2038) == 1)
if post2038:
    control = tempfile.mkdtemp(prefix='metadata-2038-control.')
    volume = tempfile.mkdtemp(prefix='metadata-2038-volume.')
    old_rows, old_stat = m.ROWS, os.stat
    try:
        m.ROWS = [('atime and mtime after signed 2038 limit', post2038[0], None)]
        class WrappedTime(object):
            def __init__(self, actual):
                self.actual = actual
            def __getattr__(self, name):
                if name == 'st_mtime':
                    return self.actual.st_mtime - 4294967296
                return getattr(self.actual, name)
        def signed_32_bit_stat(path):
            actual = old_stat(path)
            return WrappedTime(actual) if path.startswith(volume + '/') else actual
        m.os.stat = signed_32_bit_stat
        out, sys.stdout = sys.stdout, StringIO()
        try:
            rc = m.main([control, volume, '/dev/null', 'ext4'])
            said = sys.stdout.getvalue()
        finally:
            sys.stdout = out
        check('signed 32-bit mtime wrap makes 2038 parity red', rc == 1 and
              'not ok 1 - ext4: atime and mtime after signed 2038 limit' in said)
    finally:
        m.ROWS, m.os.stat = old_rows, old_stat
        import shutil
        shutil.rmtree(control); shutil.rmtree(volume)

pre1970 = [fn for name, fn, when in m.ROWS if name == 'atime and mtime in 1969']
check('1969 atime and mtime is an E5 parity row', len(pre1970) == 1)
if pre1970:
    control = tempfile.mkdtemp(prefix='metadata-1969-control.')
    volume = tempfile.mkdtemp(prefix='metadata-1969-volume.')
    old_rows, old_stat = m.ROWS, os.stat
    try:
        m.ROWS = [('atime and mtime in 1969', pre1970[0], None)]
        class ClampedTime(object):
            def __init__(self, actual):
                self.actual = actual
            def __getattr__(self, name):
                if name == 'st_mtime':
                    return 0.0
                return getattr(self.actual, name)
        def epoch_clamped_stat(path):
            actual = old_stat(path)
            return ClampedTime(actual) if path.startswith(volume + '/') else actual
        m.os.stat = epoch_clamped_stat
        out, sys.stdout = sys.stdout, StringIO()
        try:
            rc = m.main([control, volume, '/dev/null', 'ext4'])
            said = sys.stdout.getvalue()
        finally:
            sys.stdout = out
        check('silent 1969 mtime clamp makes parity red', rc == 1 and
              'not ok 1 - ext4: atime and mtime in 1969' in said)
    finally:
        m.ROWS, m.os.stat = old_rows, old_stat
        import shutil
        shutil.rmtree(control); shutil.rmtree(volume)

year2262 = [fn for name, fn, when in m.ROWS if name == 'atime and mtime across 2262 nanosecond limit']
check('2262 nanosecond-limit times are an E5 parity row', len(year2262) == 1)
if year2262:
    control = tempfile.mkdtemp(prefix='metadata-2262-control.')
    volume = tempfile.mkdtemp(prefix='metadata-2262-volume.')
    old_rows, old_stat = m.ROWS, os.stat
    try:
        m.ROWS = [('atime and mtime across 2262 nanosecond limit', year2262[0], None)]
        class WrappedNanoseconds(object):
            def __init__(self, actual):
                self.actual = actual
            def __getattr__(self, name):
                if name == 'st_mtime':
                    return -9223372036.0
                return getattr(self.actual, name)
        def signed_nanosecond_stat(path):
            actual = old_stat(path)
            return WrappedNanoseconds(actual) if path.startswith(volume + '/') else actual
        m.os.stat = signed_nanosecond_stat
        out, sys.stdout = sys.stdout, StringIO()
        try:
            rc = m.main([control, volume, '/dev/null', 'ext4'])
            said = sys.stdout.getvalue()
        finally:
            sys.stdout = out
        check('silent signed-nanosecond wrap makes 2262 parity red', rc == 1 and
              'not ok 1 - ext4: atime and mtime across 2262 nanosecond limit' in said)
    finally:
        m.ROWS, m.os.stat = old_rows, old_stat
        import shutil
        shutil.rmtree(control); shutil.rmtree(volume)

many = [fn for name, fn, when in m.ROWS if name == '32 xattrs on one file, then remove half']
if many:
    scratch = tempfile.mkdtemp(prefix='metadata-many.')
    old_xset = m.xset
    def silently_drop_one(path, name, value, *args):
        if name == 'user.many.07':
            return None
        return old_xset(path, name, value, *args)
    try:
        m.xset = silently_drop_one
        result = many[0](scratch, scratch)
    finally:
        m.xset = old_xset
        import shutil
        shutil.rmtree(scratch)
    check('many-name row detects a successful set that stores nothing', 'read 31/32' in result and 'listed 31/32' in result)
    scratch = tempfile.mkdtemp(prefix='metadata-many-remove.')
    old_xrm = m.xrm
    def silently_keep_one(path, name):
        if name == 'user.many.07':
            return None
        return old_xrm(path, name)
    try:
        m.xrm = silently_keep_one
        result = many[0](scratch, scratch)
    finally:
        m.xrm = old_xrm
        shutil.rmtree(scratch)
    check('many-name row detects a successful removal that retains data', 'gone 15/16' in result and 'listed 16/16 extra 1' in result)
    scratch = tempfile.mkdtemp(prefix='metadata-many-extra.')
    def replace_one_with_extra(path, name, value, *args):
        if name == 'user.many.07':
            return old_xset(path, 'user.extra', value, *args)
        return old_xset(path, name, value, *args)
    try:
        m.xset = replace_one_with_extra
        result = many[0](scratch, scratch)
    finally:
        m.xset = old_xset
        shutil.rmtree(scratch)
    check('many-name row detects an unexpected listed name', 'extra 1' in result)

old_rows, old_result = m.ROWS, m.result
def first_value(d, s): return 'first measured value'
def second_value(d, s): return 'second measured value'
m.ROWS = [('show first', first_value, None), ('show second', second_value, None)]
m.result = lambda fn, d, scratch: fn(d, scratch)
out, sys.stdout = sys.stdout, StringIO()
try:
    rc = m.main(['--show', 'hfs', 'volume', '/dev/null', 'ext4'])
    said = sys.stdout.getvalue()
finally:
    sys.stdout = out
    m.ROWS, m.result = old_rows, old_result
check('successful rows show both HFS+ and volume values', rc == 0 and
      said.count('#   HFS+:   first measured value') == 1 and
      said.count('#   volume: first measured value') == 1 and
      said.count('#   HFS+:   second measured value') == 1 and
      said.count('#   volume: second measured value') == 1)
wrapper = os.path.join(os.path.dirname(sys.argv[1]), '..', 'mac-metadata.sh')
invocations = [line for line in open(wrapper) if '"$HERE/lib/mac-metadata.py"' in line]
check('guest metadata runner enables complete row output', len(invocations) == 1 and
      '--show' in invocations[0])
print('1..%d' % n[0])
sys.exit(n[1])
PY
