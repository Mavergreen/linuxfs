# platform: macOS-only -- exercises Darwin formatter test binaries
"""Check every replay failure and verify generated images on Linux."""
import io
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import uuid


def exercise(binary):
    mode = str(2**64-1)
    for size, label in [(268394496-4096, b'small'), (268394496+512, b'alignment'),
                        (2**28, b''), (2**28, b'a:b'),
                        (2**28, b'a/b'), (2**28, b'a\n'),
                        (2**28, b'x' * 256), (2**28, b'\xff'), (2**28, b'\xc3'),
                        (2**28, b'\xe0'), (2**28, b'\xe0\xa0'),
                        (2**28, b'\xf0'), (2**28, b'\xf0\x90'),
                        (2**28, b'\xf0\x90\x80')]:
        if subprocess.check_output([binary, str(size), label, mode]):
            raise ValueError('invalid generation emitted bytes')
    ids = set()
    cases = [
        (268394496, b'SPIKETEST'),
        (2**28, b'Hello World'),
        (2**28, b'a' * 255),
        (2**29, b'X'),
        (2**30, b'-L'),
        (2**30, b'0123456789ab'),
        (2**32, b'Data'),
        (2**36-40960, b'My Disk'),
        (2**36, b'Max'),
        (2**37, b'My Backup Drive'),
        (2**37+4096, 'Caf\u00e9'.encode('utf-8')),
    ]
    for size, label in cases:
        stream = subprocess.check_output([binary, str(size), label, '0'])
        cmd = ['docker', 'run', '--rm', '-i', '--network', 'none',
               '-v', str(Path(__file__).resolve().parent)+':/src:ro',
               'linuxfs-gate0-host', 'python3', '/src/test-generator.py',
               str(size), label.hex()]
        container, volume, count = subprocess.check_output(cmd, input=stream).decode().split()
        for ident in (container, volume):
            if not uuid.UUID(ident).int or ident in ids:
                raise ValueError('missing or repeated UUID')
            ids.add(ident)
        if size == 268394496:
            for fail in range(1, int(count)+3):
                if subprocess.check_output([binary, str(size), label, str(fail)]):
                    raise ValueError('fault test emitted bytes')
            print(int(count)+2, 'replay refusal cases passed', flush=True)
        print(size, label.decode('utf-8'), container, volume, flush=True)


def verify(size, label_hex):
    label = bytes.fromhex(label_hex)
    stream = io.BytesIO(sys.stdin.buffer.read())
    with tempfile.NamedTemporaryFile() as image:
        image.truncate(size)
        count = 0
        volume = None
        positions = []
        for line in stream:
            pos = int(line)
            positions.append(pos)
            block = stream.read(4096)
            if len(block) != 4096 or pos % 4096 or not 0 <= pos <= size-4096:
                raise ValueError('out of range write')
            image.seek(pos)
            if image.write(block) != 4096:
                raise ValueError('short transfer')
            if block[32:36] == b'APSB':
                if volume or block[704:960].split(b'\0')[0] != label:
                    raise ValueError('incorrect APFS volume')
                volume = uuid.UUID(bytes=block[240:256])
            count += 1
        if not volume or positions[-2:] != [8192, 0] or positions.count(0) != 1:
            raise ValueError('missing volume or wrong publication order')
        image.seek(0)
        sb = image.read(4096)
        image.seek(8192)
        if image.read(4096) != sb or struct.unpack_from('<4sIQ', sb, 32) != (b'NXSB', 4096, size//4096):
            raise ValueError('container geometry mismatch')
        container = uuid.UUID(bytes=sb[72:88])
        if subprocess.check_output(['blkid','-p','-s','UUID','-o','value', image.name]).decode().strip() != str(container):
            raise ValueError('container UUID mismatch')
        subprocess.run(['apfsck', image.name], check=True, stdout=subprocess.DEVNULL)
        print(container, volume, count)


if __name__ == '__main__':
    if len(sys.argv) == 2:
        exercise(sys.argv[1])
    else:
        verify(int(sys.argv[1]), sys.argv[2])
