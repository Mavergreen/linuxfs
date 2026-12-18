"""Check the host-created GPT scratch before attaching it to the VM."""
import hashlib
import os
import stat
import sys

with os.fdopen(os.open(sys.argv[1], os.O_RDONLY | os.O_NOFOLLOW), 'rb') as image:
    st = os.fstat(image.fileno())
    if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1 or st.st_size != 256 << 20:
        sys.exit('unexpected scratch file')
    image.seek(18432)
    marker = ('linuxfs-scratch:' + os.environ['LINUXFS_ERASE_SPIKE_NONCE']).encode()
    if image.read(512) != marker.ljust(512,b'\0'):
        sys.exit('marker missing after creating empty GPT')
    image.seek(20480)
    previous = len(sys.argv) == 3
    digest = hashlib.sha256()
    remaining = 268394496
    while remaining:
        n = min(remaining,1 << 20)
        block = image.read(n)
        digest.update(block)
        if len(block)!=n or (not previous and block!=bytes(n)):
            sys.exit('unexpected initial scratch content')
        remaining -= n
    if previous and digest.hexdigest()!=sys.argv[2]:
        sys.exit('old filesystem changed during GPT setup')
print('scratch marker intact outside verified partition',digest.hexdigest())
