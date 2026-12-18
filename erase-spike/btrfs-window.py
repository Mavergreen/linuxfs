"""Extract the fixed first GPT slice from an effective raw image on Linux."""
import hashlib
import os
import stat
import subprocess
import tempfile

MIB = 1 << 20
SIZE = 384 * MIB
START = MIB
LENGTH = 256 * MIB
END = START + LENGTH


def chunks(fd, start, end):
    for offset in range(start, end, MIB):
        count = min(MIB, end - offset)
        data = os.pread(fd, count, offset)
        if len(data) != count:
            raise ValueError('short image read')
        yield data


def extract(raw, view, out):
    stats = [os.fstat(fd) for fd in (raw, view, out)]
    if (not all(stat.S_ISREG(s.st_mode) for s in stats) or
            len({(s.st_dev, s.st_ino) for s in stats}) != 3 or
            stats[2].st_size or stats[2].st_nlink):
        raise ValueError('require separate regular images and fresh anonymous output')
    if stats[0].st_size != SIZE or stats[1].st_size != SIZE:
        raise ValueError('unexpected disk length')
    for start, end in ((0, START), (END, SIZE)):
        for i, data in enumerate(chunks(view, start, end)):
            offset = start + i * MIB
            if data != os.pread(raw, len(data), offset):
                raise ValueError('outside change in block starting at %d' % offset)
        print('outside unchanged [%d,%d)' % (start, end))
    digest = hashlib.sha256()
    for i, data in enumerate(chunks(view, START, END)):
        if os.pwrite(out, data, i * MIB) != len(data):
            raise ValueError('short slice export')
        digest.update(data)
    os.fsync(out)
    if os.fstat(out).st_size != LENGTH:
        raise ValueError('unexpected export length')
    received = hashlib.sha256()
    for data in chunks(out, 0, LENGTH):
        received.update(data)
    if digest.digest() != received.digest():
        raise ValueError('slice export digest mismatch')
    print('slice export base=%d length=%d sha256=%s' % (START, LENGTH, digest.hexdigest()))


def check_blank(fd):
    if os.fstat(fd).st_size != LENGTH:
        raise ValueError('unexpected slice length')
    result = subprocess.run(['cmp', '-n', str(LENGTH), '/proc/self/fd/%d' % fd, '/dev/zero'],
                            pass_fds=(fd,))
    if result.returncode:
        raise ValueError('nonzero slice' if result.returncode == 1 else 'blank comparison failed')
    print('Linux cmp verified 268435456 zero bytes')


def verify_dry(raw, top, root):
    with tempfile.TemporaryFile(dir=root) as view, tempfile.TemporaryFile(dir=root) as out:
        overlay = '/proc/self/fd/%d' % top
        effective = '/proc/self/fd/%d' % view.fileno()
        fds = (raw, top, view.fileno())
        subprocess.run(['qemu-img', 'convert', '-f', 'qcow2', '-O', 'raw', overlay, effective],
                       pass_fds=fds, check=True)
        subprocess.run(['qemu-img', 'compare', '-f', 'qcow2', '-F', 'raw', overlay, effective],
                       pass_fds=fds, check=True)
        extract(raw, view.fileno(), out.fileno())
        check_blank(out.fileno())
