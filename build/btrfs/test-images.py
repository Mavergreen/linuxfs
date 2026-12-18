# platform: macOS-only -- exercises Darwin formatter test binaries
"""Run the Darwin generator and validate its operation stream on Linux."""
import io
import pathlib
import struct
import subprocess
import sys
import tempfile


def generate(binary):
    for size, label in [(268394496-4096,'small'), (268394495,'tiny'), (268394496+512,'unaligned'),
                        (2**36+4096,'large'), (2**28,''), (2**28,'a:b'),
                        (2**28,'a/b'), (2**28,'a\n'), (2**28,'0123456789ab')]:
        run = subprocess.run([binary, str(size), label], stdout=subprocess.PIPE)
        if run.returncode != 3 or run.stdout:
            raise ValueError('invalid invocation produced output')
    ids = set()
    for size, label in [(268394496,'Hello World'), (2**28,'A'), (2**30,'-L'),
                        (2**32+4096,'Data'), (2**36-40960,'My Disk'), (2**36,'Max')]:
        data = subprocess.check_output([binary,str(size),label])
        cmd = ['docker','run','--rm','-i','--network','none','-v',str(pathlib.Path.cwd())+':/src:ro',
               'linuxfs-gate0-host','python3','/src/test-images.py',str(size),label]
        uuid = subprocess.check_output(cmd,input=data).decode().strip()
        if not uuid or uuid in ids:
            raise ValueError('missing or repeated UUID')
        ids.add(uuid)
        print(size,label,uuid,flush=True)


def verify(size, label):
    stream = io.BytesIO(sys.stdin.buffer.read())
    with tempfile.NamedTemporaryFile() as image:
        image.truncate(size)
        writes = flushes = 0
        sequence = []
        while True:
            header = stream.readline()
            if not header:
                break
            pos, length = map(int,header.split())
            if not length and not pos:
                sequence.append(0)
                flushes += 1
                continue
            if not (0 <= pos <= size-length and 0 < length <= 16384 and
                    not pos%512 and not length%512):
                raise ValueError('invalid transfer')
            block = stream.read(length)
            image.seek(pos)
            if len(block)!=length or image.write(block)!=length:
                raise ValueError('short transfer')
            sequence.append(pos if pos else -1)
            writes += 1
        if not writes or not flushes or length:
            raise ValueError('missing write or final barrier')
        if sequence[-6:] != [0,65536,0,67108864,0,0]:
            raise ValueError('incorrect final superblock or flush order')
        image.flush()
        ids = set()
        for pos in (65536,67108864):
            image.seek(pos)
            sb = image.read(4096)
            crc = 0xffffffff
            for byte in sb[32:]:
                crc ^= byte
                for _ in range(8):
                    crc = (crc >> 1) ^ (0x82f63b78 if crc & 1 else 0)
            if sb[:32] != struct.pack('<I',crc ^ 0xffffffff) + bytes(28):
                raise ValueError('invalid superblock checksum')
            ids.add(sb[32:48])
            for offset, expected in [(48,pos),(112,size),(136,1),(209,size)]:
                if struct.unpack_from('<Q',sb,offset)[0]!=expected:
                    raise ValueError('unexpected superblock geometry')
            if sb[64:72]!=b'_BHRfS_M' or sb[299:555].split(b'\0')[0]!=label.encode():
                raise ValueError('magic or label mismatch')
        if len(ids)!=1 or bytes(16) in ids:
            raise ValueError('inconsistent UUID')
        subprocess.run(['btrfs','check','--readonly',image.name],check=True,
                       stdout=subprocess.DEVNULL)
        print(ids.pop().hex())


if __name__ == '__main__':
    if len(sys.argv)==2:
        generate(sys.argv[1])
    else:
        verify(int(sys.argv[1]),sys.argv[2])
