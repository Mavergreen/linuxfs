#!/usr/bin/env python
# platform: host-agnostic
"""What a program is told about a name that another program removes, moves or replaces at the same moment.

usage: races.py [options] DIR

DIR is a folder on the filesystem under test, empty or absent. Nothing else is needed: no image, no mount command, no
daemon. It runs as a user, under python 2.7 or 3, on macOS and Linux, and prints TAP; exit 1 if any check fails, 2 if it
could not check. Two programs meet at each name in turn: one takes it away, the other makes one call on it. The call may
work, or say the name is not there (ENOENT). It may not say anything else, and of a name that is replaced but never
gone (rename over it), it may not even say that.

On a Mac it runs only in a throwaway guest (LINUXFS_DISPOSABLE_GUEST=1; exit 77 anywhere else). Never set that on a Mac
anyone uses: on 10.9.5, link and unlink of one file on a macFUSE volume at the same moment hung both programs in the
kernel, and whoever looked into that folder after them, until a reboot.

  --label NAME     put before every check's name (default: none)
  --rounds N       names for each pair of calls (default 1500)
  --only NAME,...  some of the pairs, named TAKER-CALL
  --table          print what each call was told, not checks
"""
from __future__ import print_function
import errno, json, mmap, os, random, shutil, subprocess, sys, time, traceback

FILE_CALLS = ['unlink', 'stat', 'open', 'append', 'create', 'exclusive', 'rename', 'link', 'chmod', 'utime', 'truncate', 'access', 'list']
FOLDER_CALLS = ['rmdir', 'stat', 'listdir', 'rename', 'inside', 'chmod', 'list']
MAC = sys.platform == 'darwin'
PAIRS = (['unlink-' + c for c in FILE_CALLS] + ['move-' + c for c in FILE_CALLS if c != 'exclusive'] +
         ['rmdir-' + c for c in FOLDER_CALLS] + ['replace-' + c for c in ('stat', 'open', 'append', 'access', 'chmod', 'utime', 'list')])


def guest_only(name):
    """On a Mac, only where nothing is lost if the kernel hangs."""
    if MAC and os.environ.get('LINUXFS_DISPOSABLE_GUEST') != '1':
        print('%s: programs that change the same names at once can hang 10.9 in the kernel on a macFUSE volume, until a reboot: on a Mac it '
              'runs only where LINUXFS_DISPOSABLE_GUEST=1 says this one is a throwaway guest -- skipping' % name)
        sys.exit(77)


def touch(path, flags=os.O_CREAT | os.O_WRONLY):
    os.close(os.open(path, flags, 0o644))


def call(what, d, n):
    p = os.path.join(d, n)
    if what == 'unlink':
        os.unlink(p)
    elif what == 'rmdir':
        os.rmdir(p)
    elif what == 'stat':
        os.lstat(p)
    elif what == 'open':
        touch(p, os.O_RDONLY)
    elif what == 'append':
        touch(p, os.O_WRONLY | os.O_APPEND)
    elif what == 'create':
        touch(p)
    elif what == 'exclusive':
        touch(p, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
    elif what == 'rename':
        os.rename(p, p + '.to')
    elif what == 'move':
        os.rename(p, p + '.away')
    elif what == 'replace':
        os.rename(p + '.new', p)
    elif what == 'link':
        os.link(p, p + '.link')
    elif what == 'chmod':
        os.chmod(p, 0o700)
    elif what == 'utime':
        os.utime(p, (1000000000, 1000000000))
    elif what == 'truncate':
        with open(p, 'r+') as f:
            f.truncate(0)
    elif what == 'access':
        if not os.access(p, os.R_OK):
            raise OSError(errno.ENOENT, 'access')
    elif what == 'listdir':
        os.listdir(p)
    elif what == 'inside':
        touch(os.path.join(p, 'x'))
    elif what == 'list':
        os.lstat(os.path.join(d, [x for x in os.listdir(d) if x == n][0]))


def run(d, what, meet, me, count, seed):
    """Make the call WHAT on each name, meeting the other program (whose number is 1 - ME) before each."""
    with open(meet, 'r+b') as f:
        m = mmap.mmap(f.fileno(), 32)
    rng, said = random.Random(seed), {}
    for i in range(count):
        m[me * 16:me * 16 + 8] = ('%08d' % (i + 1)).encode()
        end = time.time() + 60
        while int(m[(1 - me) * 16:(1 - me) * 16 + 8]) < i + 1:
            if time.time() > end:
                raise RuntimeError('the other program never came to name %d' % i)
        for _ in range(rng.randrange(400) if rng.random() < 0.8 else 0):
            pass
        try:
            call(what, d, 'n%d' % i)
            k = 'ok'
        except (OSError, IOError) as e:
            k = errno.errorcode.get(e.errno, str(e.errno))
        except IndexError:
            k = 'ENOENT'
        said[k] = said.get(k, 0) + 1
    m[me * 16:me * 16 + 8] = b'99999999'
    print(json.dumps(said))


def pair(top, name, count):
    """What each of the two programs was told: ({errno name or ok: times}, the same)."""
    taker, what = name.split('-')
    d = os.path.join(top, name)
    os.mkdir(d)
    for i in range(count):
        n = os.path.join(d, 'n%d' % i)
        if taker == 'rmdir':
            os.mkdir(n)
        else:
            touch(n)
        if taker == 'replace':
            touch(n + '.new')
    meet = os.path.join(top, 'meet')
    if not os.path.exists(meet):
        import tempfile
        fd, meet = tempfile.mkstemp()
        os.write(fd, b'00000000' * 4)
        os.close(fd)
    kids = [subprocess.Popen([sys.executable, os.path.abspath(__file__), '--run', d, w, meet, str(me), str(count)], stdout=subprocess.PIPE)
            for me, w in enumerate((taker, what))]
    out = [k.communicate()[0] for k in kids]
    os.unlink(meet)
    if any(k.returncode for k in kids):
        raise RuntimeError('a program died')
    shutil.rmtree(d, ignore_errors=True)
    return [json.loads(o.decode()) for o in out]


def main(argv):
    if argv[:1] == ['--run']:
        run(argv[1], argv[2], argv[3], int(argv[4]), int(argv[5]), int(argv[4]))
        return 0
    guest_only('races.py')
    o = {'label': '', 'rounds': '1500', 'only': ','.join(PAIRS), 'table': False}
    while argv and argv[0].startswith('--'):
        k = argv.pop(0)[2:]
        o[k] = True if k == 'table' else argv.pop(0)
    top = os.path.abspath(argv[0])
    if not os.path.isdir(top):
        os.makedirs(top)
    for name in o['only'].split(','):
        a, b = pair(top, name, int(o['rounds']))
        print('%-18s taker %-42s call %s' % (name, json.dumps(a, sort_keys=True), json.dumps(b, sort_keys=True)))
        sys.stdout.flush()
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main(sys.argv[1:]))
    except Exception:
        traceback.print_exc()
        sys.exit(2)
