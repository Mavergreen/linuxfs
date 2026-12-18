# platform: macOS-only -- exercises Darwin formatter test binaries
"""Read-only probe against a generated image with simulated damaged reads."""
import ctypes as c
import errno
import io
import os
import struct
import subprocess
import sys
import tempfile
import unittest

check = c.CFUNCTYPE(c.c_int,c.c_void_p)
read = c.CFUNCTYPE(c.c_ssize_t,c.c_void_p,c.c_void_p,c.c_size_t,c.c_int64,use_errno=True)


class Slice(c.Structure):
    _fields_ = [('context',c.c_void_p),('length',c.c_uint64),('check',check),
                ('read',read),('write',c.c_void_p),('flush',c.c_void_p)]


def crc(block):
    v=0xffffffff
    for x in block[32:]:
        v ^= x
        for _ in range(8):
            v=(v >> 1) ^ (0x82f63b78 if v & 1 else 0)
    struct.pack_into('<I',block,0,v^0xffffffff)


class Probe(unittest.TestCase):
    def probe(self, mutate=lambda pos,data: None, length=268394496, fail=0, stale=0):
        calls=[]
        errors=[]
        @read
        def get(ctx,buf,n,pos):
            try:
                calls.append(pos)
                self.assertEqual(pos%4096,0)
                self.assertTrue(0<=pos<=length-n)
                data=bytearray(os.pread(image.fileno(),n,pos))
                self.assertEqual(len(data),n)
                mutate(pos,data)
                c.memmove(buf,bytes(data),n)
                return n-512 if len(calls)==fail else n
            except Exception as error:
                errors.append(error)
                c.set_errno(errno.EIO)
                return -1
        target=Slice(None,length,check(lambda ctx: len(calls)+1!=stale),get,None,None)
        rc=lib.btrfs_single_source(c.byref(target))
        if errors:
            raise errors[0]
        return rc

    def test_good(self):
        self.assertEqual(self.probe(),1)

    def test_cleared_prefix(self):
        def cleared(offset,data):
            if offset<5<<20:
                data[:]=bytes(len(data))
        self.assertEqual(self.probe(cleared),0)

    def test_geometry(self):
        for length in [0,268394496-4096,268394497,2**36+4096]:
            self.assertEqual(self.probe(length=length),0)

    def test_io(self):
        for i in range(1,17):
            self.assertEqual(self.probe(fail=i),0)
            self.assertEqual(self.probe(stale=i),0)

    def test_mixed_or_damaged(self):
        for pos in [0,65536,67108864,268394496-65536,22036480,30425088]:
            def damage(offset,data):
                if offset==pos:
                    data[-1]^=1
            self.assertEqual(self.probe(damage),0)

    def test_headers(self):
        for index,value in [(136,2),(88,0),(88,30408704),(112,2**36),(198,255),(199,1),
                            (267,0),(820,2**64-1),(884,2**64-1),(916,22020096),
                            (2859+112,2),(96,1),(188,0xffff)]:
            def damage(offset,data):
                if len(data)==4096:
                    struct.pack_into('<Q',data,index,value)
                    crc(data)
            with self.subTest(index=index):
                self.assertEqual(self.probe(damage),0)

    def test_missing_roots(self):
        def damage(offset,data):
            if len(data)==16384 and offset not in (22036480,30425088):
                data[:]=bytes(len(data))
        self.assertEqual(self.probe(damage),0)

    def test_device_extents(self):
        for index in (64,96,100,101,126,134,135,143,147,16384-88,
                      16384-80,16384-72,16384-64,16384-56):
            def damage(offset,data):
                if len(data)==16384 and struct.unpack_from('<Q',data,88)[0]==4:
                    data[index]^=3
                    crc(data)
            with self.subTest(index=index):
                self.assertEqual(self.probe(damage),0)

    def test_device_tree_pointer(self):
        for field in (None,160,176,238,239):
            def damage(offset,data):
                if len(data)!=16384 or struct.unpack_from('<Q',data,88)[0]!=1:
                    return
                pos=101+struct.unpack_from('<I',data,101+25+17)[0]
                if field is None:
                    data[pos:pos+439]=bytes(439)
                else:
                    data[pos+field]^=128
                crc(data)
            self.assertEqual(self.probe(damage),0)

    def test_root_items(self):
        for index in (32,48,80,88,96,100,101,118,122):
            def damage(offset,data):
                if len(data)==16384 and offset not in (22036480,30425088):
                    data[index]^=128
                    crc(data)
            self.assertEqual(self.probe(damage),0)

    def test_chunk_tree(self):
        for index,value in [(32,0),(48,1),(80,0),(88,1),(96,2**32-1),(100,1),
                            (101,2),(118,2**32-1),(122,0),(126,1),(134,216),
                            (143,0),(147,1),(16384-98,2),(16384-98-80+48,2),
                            (16384-98-80+56,22020096),(16384-98-80+64,0)]:
            def damage(offset,data):
                if len(data)==16384 and offset in (22036480,30425088):
                    struct.pack_into('<Q',data,index,value)
                    crc(data)
            with self.subTest(index=index):
                self.assertEqual(self.probe(damage),0)


if __name__=='__main__':
    lib=c.CDLL(sys.argv[1],use_errno=True)
    lib.btrfs_single_source.argtypes=[c.POINTER(Slice)]
    with tempfile.TemporaryFile() as image:
        image.truncate(268394496)
        stream=io.BytesIO(subprocess.check_output([sys.argv[2],'268394496','Test']))
        while True:
            header=stream.readline()
            if not header: break
            pos,n=map(int,header.split())
            if not 0<=pos<=268394496-n or not 0<=n<=16384: raise ValueError(header)
            image.seek(pos)
            if image.write(stream.read(n))!=n: raise ValueError('short write')
        image.flush()
        unittest.main(argv=sys.argv[:1])
