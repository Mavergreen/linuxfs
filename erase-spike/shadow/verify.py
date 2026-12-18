"""Reconstruct a sparse memory export on Linux after the VM disk comparison."""
import hashlib
import re
import subprocess
import sys
import tempfile

SIZE = 256 << 20
PAGE = 4096


def digest(path):
    h = hashlib.sha256()
    with open(path, 'rb') as image:
        for chunk in iter(lambda: image.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def restore(stream, image):
    image.truncate(SIZE)
    previous = -1
    for line in stream:
        if re.fullmatch(r'SHADOW sha256 [0-9a-f]{64}\n', line):
            if previous < 0 or stream.read(1):
                raise ValueError('empty or trailing data')
            image.flush()
            expected = line.split()[2]
            if digest(image.name) != expected:
                raise ValueError('memory export digest mismatch')
            return expected
        if not re.fullmatch(r'SHADOW [0-9]{1,9} [0-9a-f]{8192}\n', line):
            raise ValueError('invalid page')
        _, offset, data = line.split()
        offset = int(offset)
        if offset <= previous or offset % PAGE or offset >= SIZE:
            raise ValueError('invalid offset')
        previous = offset
        image.seek(offset)
        image.write(bytes.fromhex(data))
    raise ValueError('missing digest')


def verify(path, log, run):
    with tempfile.NamedTemporaryFile() as image, open(path, encoding='ascii') as stream:
        expected = restore(stream, image)
        with open(log) as evidence:
            receipts = [line.strip() for line in evidence if line.startswith('memory receipt ')]
        if receipts != ['memory receipt ' + run + ' ' + expected]:
            raise ValueError('missing or stale guest receipt')
        name = image.name
        probe = subprocess.check_output(['blkid', '-p', '-o', 'export', name], text=True)
        if not {'TYPE=btrfs', 'LABEL=SPIKETEST'} <= set(probe.splitlines()):
            raise ValueError(probe)
        info = subprocess.check_output(['btrfs', 'inspect-internal', 'dump-super', name], text=True)
        for key, value in [('num_devices', 1), ('total_bytes', SIZE), ('sectorsize', 4096),
                           ('nodesize', 16384), ('dev_item.total_bytes', SIZE)]:
            if not re.search(r'^' + re.escape(key) + r'[ \t]+' + str(value) + '$', info, re.M):
                raise ValueError(info)
        subprocess.run(['btrfs', 'check', '--readonly', name], check=True)
        if digest(name) != expected:
            raise ValueError('checker changed image')
        print('Verified single-device SPIKETEST 256 MiB memory image sha256', expected)


if __name__ == '__main__':
    verify(*sys.argv[1:])
