"""Validate the installed APFS formatter's initial 256 MiB VM slice."""
from pathlib import Path
import hashlib
import struct
import subprocess
import sys
import uuid

image = Path(sys.argv[1])
if image.is_symlink() or not image.is_file() or image.stat().st_size != 268394496:
    sys.exit('bad export')
before = hashlib.sha256(image.read_bytes()).digest()
with image.open('rb') as stream:
    nx = stream.read(4096)
    stream.seek(8192)
    if nx != stream.read(4096) or struct.unpack_from('<4sIQ', nx, 32) != (b'NXSB',4096,65526):
        sys.exit('unexpected container')
    stream.seek(1404928)
    vol = stream.read(4096)
    if vol[32:36]!=b'APSB' or vol[704:960].split(b'\0')[0]!=b'SPIKETEST':
        sys.exit('unexpected volume')
    if struct.unpack_from('<Q',vol,264)[0]!=1:
        sys.exit('unexpected APFS flags')
    c = uuid.UUID(bytes=nx[72:88])
    v = uuid.UUID(bytes=vol[240:256])
if not c.int or not v.int or c == v:
    sys.exit('unexpected IDs')
for key, value in [('TYPE','apfs'),('UUID',str(c))]:
    if subprocess.check_output(['blkid','-p','-s',key,'-o','value',str(image)]).decode().strip()!=value:
        sys.exit('unexpected blkid result')
subprocess.run(['apfsck',str(image)], check=True)
if hashlib.sha256(image.read_bytes()).digest()!=before:
    sys.exit('APFS check mutated image')
print('APFS SPIKETEST', c, v, before.hex())
