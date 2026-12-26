#!/usr/bin/env python3
# platform: host-agnostic
"""usage: apfs-checkpoint.py IN NEWER TORN PASTEND MANY
       apfs-checkpoint.py --rdonly IN DATALESS SEALED VOLRO NXRO

From IN, an untouched mkapfs image, makes the containers linux-apfs-rw leaves after it writes (spec: tools/probe.c
apfs_nx). NEWER: block 0 is left as mkapfs wrote it (xid 1), while a newer checkpoint superblock (xid 2) in the
checkpoint descriptor area points to a new object map, whose volume 0 is a copy renamed "Renamed"; the old object
map's block is then reused for file data. A real one was measured on a USB stick written by run 51805524707's
lklfuse: block 0 still xid 1 with omap block 5700, which held ASCII file data, and the live checkpoint xid 16 with
omap 1933312. TORN: NEWER plus a still newer checkpoint superblock (xid 3) whose checksum is wrong, as a write cut
short leaves it. PASTEND: IN with its object map's value offset 16 bytes past the end of the value area, so the
value would lie just before the block. MANY: IN with a checkpoint descriptor area of 4096 blocks (16 MiB), more than
the probe reads. Both are checksummed, as whoever crafts one would.

--rdonly: from IN, a mkapfs image, written to or not, containers linux-apfs-rw mounts read-only alone (spec: linux-apfs-rw
super.c apfs_check_vol_features, apfs_check_nx_features): every copy of volume 0's superblock with APFS_INCOMPAT_DATALESS_SNAPS
(DATALESS), with APFS_INCOMPAT_SEALED_VOLUME (SEALED: only the bit, with none of a sealed volume's structures) or with an
unknown read-only-compatible feature (VOLRO), and every copy of the container superblock with an unknown
read-only-compatible feature (NXRO). Every changed block is checksummed again."""
import struct
import sys

BS = 4096


def fletcher64(b):
    s1 = s2 = 0
    for (w,) in struct.iter_unpack('<I', b[8:]):
        s1 = (s1 + w) % 0xffffffff
        s2 = (s2 + s1) % 0xffffffff
    lo = 0xffffffff - (s1 + s2) % 0xffffffff
    hi = 0xffffffff - (s1 + lo) % 0xffffffff
    return lo | hi << 32


def seal(b):
    struct.pack_into('<Q', b, 0, fletcher64(bytes(b)))


def u32(b, o):
    return struct.unpack_from('<I', b, o)[0]


def u64(b, o):
    return struct.unpack_from('<Q', b, o)[0]


def main(src, newer, torn, pastend, many):
    img = bytearray(open(src, 'rb').read())
    blk = lambda n: bytearray(img[n * BS:(n + 1) * BS])

    def put(n, b):
        img[n * BS:(n + 1) * BS] = b

    nx = blk(0)
    assert nx[32:36] == b'NXSB' and u32(nx, 36) == BS and u64(nx, 16) == 1
    desc_n, desc_base, fs0, omap_at = u32(nx, 104), u64(nx, 112), u64(nx, 184), u64(nx, 160)
    assert not desc_n & 0x80000000
    used = {n for n in range(desc_base, desc_base + desc_n) if any(img[n * BS:(n + 1) * BS])}
    free = [n for n in range(len(img) // BS - 1, 0, -1) if not any(img[n * BS:(n + 1) * BS])][:3]
    slots = [n for n in range(desc_base, desc_base + desc_n) if n not in used]
    new_omap, new_tree, new_apsb = free

    crafted = bytearray(img)
    tree_at = u64(blk(omap_at), 48)
    bad = blk(tree_at)
    toc = 56 + struct.unpack_from('<H', bad, 40)[0]
    struct.pack_into('<H', bad, toc + 2, BS - 40 + 16)
    seal(bad)
    crafted[tree_at * BS:(tree_at + 1) * BS] = bad
    open(pastend, 'wb').write(crafted)
    crafted = bytearray(img)
    bad = blk(0)
    struct.pack_into('<I', bad, 104, 4096)
    seal(bad)
    crafted[:BS] = bad
    open(many, 'wb').write(crafted)

    omap = blk(omap_at)
    tree = blk(u64(omap, 48))
    flags, level, nkeys = struct.unpack_from('<HHI', tree, 32)
    toff, tlen = struct.unpack_from('<HH', tree, 40)
    assert flags & 7 == 7 and level == 0
    keys, vend = 56 + toff + tlen, BS - 40
    apsb_at = None
    for i in range(nkeys):
        e = 56 + toff + 4 * i
        k = keys + struct.unpack_from('<H', tree, e)[0]
        v = vend - struct.unpack_from('<H', tree, e + 2)[0]
        if u64(tree, k) == fs0:
            apsb_at = u64(tree, v + 8)
            struct.pack_into('<Q', tree, k + 8, 2)
            struct.pack_into('<Q', tree, v + 8, new_apsb)
    assert apsb_at

    apsb = blk(apsb_at)
    assert apsb[32:36] == b'APSB'
    apsb[704:704 + 256] = b'Renamed'.ljust(256, b'\0')
    struct.pack_into('<Q', apsb, 16, 2)
    seal(apsb)
    put(new_apsb, apsb)
    struct.pack_into('<QQ', tree, 8, new_tree, 2)
    seal(tree)
    put(new_tree, tree)
    struct.pack_into('<QQ', omap, 8, new_omap, 2)
    struct.pack_into('<Q', omap, 48, new_tree)
    seal(omap)
    put(new_omap, omap)
    nx2 = bytearray(nx)
    struct.pack_into('<Q', nx2, 16, 2)
    struct.pack_into('<Q', nx2, 160, new_omap)
    seal(nx2)
    put(slots[0], nx2)
    put(omap_at, bytearray((b'file data, as linux-apfs-rw reuses a freed block. ' * 100)[:BS]))
    open(newer, 'wb').write(img)

    nx3 = bytearray(nx2)
    struct.pack_into('<Q', nx3, 16, 3)
    struct.pack_into('<Q', nx3, 160, omap_at)
    seal(nx3)
    nx3[200] ^= 0xff
    put(slots[1], nx3)
    open(torn, 'wb').write(img)


def rdonly(src, dataless, sealed, volro, nxro):
    img = open(src, 'rb').read()

    def put(out, magic, off, bit):
        new, done = bytearray(img), 0
        for at in range(0, len(img), BS):
            b = new[at:at + BS]
            if b[32:36] == magic and u64(b, 0) == fletcher64(bytes(b)):
                struct.pack_into('<Q', b, off, u64(b, off) | bit)
                seal(b)
                new[at:at + BS] = b
                done += 1
        assert done
        open(out, 'wb').write(new)

    put(dataless, b'APSB', 56, 0x2)
    put(sealed, b'APSB', 56, 0x20)
    put(volro, b'APSB', 48, 1 << 40)
    put(nxro, b'NXSB', 56, 1 << 40)


if __name__ == '__main__':
    if len(sys.argv) == 7 and sys.argv[1] == '--rdonly':
        rdonly(*sys.argv[2:])
        sys.exit()
    if len(sys.argv) != 6:
        sys.exit(__doc__)
    main(*sys.argv[1:])
