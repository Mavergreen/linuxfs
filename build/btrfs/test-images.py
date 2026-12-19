# platform: macOS-only -- exercises Darwin formatter test binaries
"""Run the Darwin generator and validate its operation stream on Linux."""
import io
import pathlib
import struct
import subprocess
import sys
import tempfile


def generate(binary):
    for size, label in [(268394496-4096, b'small'), (268394495, b'tiny'),
                        (268394496+512, b'unaligned'), (2**28, b''),
                        (2**28, b'a:b'), (2**28, b'a/b'), (2**28, b'a\n'),
                        (2**28, b'x' * 256), (2**28, b'\xff'), (2**28, b'\xc3'),
                        (2**28, b'\xe0'), (2**28, b'\xe0\xa0'),
                        (2**28, b'\xf0'), (2**28, b'\xf0\x90'),
                        (2**28, b'\xf0\x90\x80')]:
        run = subprocess.run([binary, str(size), label], stdout=subprocess.PIPE)
        if run.returncode != 3 or run.stdout:
            raise ValueError('invalid invocation produced output')
    ids = set()
    cases = [
        (268394496, b'Hello World'),
        (2**28, b'A'),
        (2**28, b'a' * 255),
        (2**30, b'-L'),
        (2**30, b'0123456789ab'),
        (2**32+4096, b'Data'),
        (2**36-40960, b'My Disk'),
        (2**36, b'Max'),
        (2**37, b'My Backup Drive'),
        (2**37+4096, 'Caf\u00e9'.encode('utf-8')),
        (2**38, b'Exact256G'),
        (2**38+4096, b'Big Disk'),
    ]
    for size, label in cases:
        data = subprocess.check_output([binary, str(size), label])
        cmd = ['docker', 'run', '--rm', '-i', '--network', 'none',
               '-v', str(pathlib.Path.cwd())+':/src:ro',
               'linuxfs-gate0-host', 'python3', '/src/test-images.py',
               str(size), label.hex()]
        uuid = subprocess.check_output(cmd, input=data).decode().strip()
        if not uuid or uuid in ids:
            raise ValueError('missing or repeated UUID')
        ids.add(uuid)
        print(size, label.decode('utf-8'), uuid, flush=True)


def verify(size, label_hex):
    label = bytes.fromhex(label_hex)
    stream = io.BytesIO(sys.stdin.buffer.read())
    with tempfile.NamedTemporaryFile() as image:
        image.truncate(size)
        writes = flushes = 0
        sequence = []
        length = 0
        while True:
            header = stream.readline()
            if not header:
                break
            pos, length = map(int, header.split())
            if not length and not pos:
                sequence.append(0)
                flushes += 1
                continue
            if not (0 <= pos <= size-length and 0 < length <= 16384 and
                    not pos%4096 and not length%4096):
                raise ValueError('invalid or non-4K-aligned transfer')
            block = stream.read(length)
            image.seek(pos)
            if len(block) != length or image.write(block) != length:
                raise ValueError('short transfer')
            sequence.append(pos if pos else -1)
            writes += 1
        if not writes or not flushes or length:
            raise ValueError('missing write or final barrier')
        has_sb2 = size >= 2**38 + 4096
        expected_tail = ([0, 65536, 0, 67108864, 274877906944, 0, 0]
                         if has_sb2 else [0, 65536, 0, 67108864, 0, 0])
        if sequence[-len(expected_tail):] != expected_tail:
            raise ValueError('incorrect final superblock or flush order')
        image.flush()
        ids = set()
        sb_positions = (65536, 67108864, 274877906944) if has_sb2 else (65536, 67108864)
        for pos in sb_positions:
            image.seek(pos)
            sb = image.read(4096)
            crc = 0xffffffff
            for byte in sb[32:]:
                crc ^= byte
                for _ in range(8):
                    crc = (crc >> 1) ^ (0x82f63b78 if crc & 1 else 0)
            if sb[:32] != struct.pack('<I', crc ^ 0xffffffff) + bytes(28):
                raise ValueError('invalid superblock checksum')
            ids.add(sb[32:48])
            for offset, expected in [(48, pos), (112, size), (136, 1), (209, size)]:
                if struct.unpack_from('<Q', sb, offset)[0] != expected:
                    raise ValueError('unexpected superblock geometry')
            if sb[64:72] != b'_BHRfS_M' or sb[299:555].split(b'\0')[0] != label:
                raise ValueError('magic or label mismatch')
        if len(ids) != 1 or bytes(16) in ids:
            raise ValueError('inconsistent UUID')
        subprocess.run(['btrfs', 'check', '--readonly', image.name], check=True,
                       stdout=subprocess.DEVNULL)
        for super_idx in (range(1, 3) if has_sb2 else range(1, 2)):
            subprocess.run(['btrfs', 'check', '--readonly', '--super', str(super_idx),
                            image.name], check=True, stdout=subprocess.DEVNULL)
        print(ids.pop().hex())


if __name__ == '__main__':
    if len(sys.argv) == 2:
        generate(sys.argv[1])
    else:
        verify(int(sys.argv[1]), sys.argv[2])
