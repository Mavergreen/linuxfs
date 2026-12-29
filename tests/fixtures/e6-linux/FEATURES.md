# E6 Linux maker feature evidence

Measured 2026-12-29 in `linuxfs-gate0-host` (e2fsprogs 1.47.2), using the
isolated `linuxfs-e6-maker-work` Docker volume. Mount runs were admitted by
`mavergreen-shipyard/.superpowers/tools/big-job --cpus 1 --minutes 4`.

| Maker variant | Kernel native outcome | linuxfs outcome | Remaining |
| --- | --- | --- | --- |
| ext4 `metadata_csum_seed` | Read-only mount and `e2fsck -fn` clean; manifest readback passed | Pinned linuxfs read-only mount matched manifest; a new-file write gave EROFS; image hash and `e2fsck -fn` clean | RW clone/return-to-maker check, 10.9 guest and full feature matrix |
| ext4 `inline_data` | Read-only mount and `e2fsck -fn` clean; manifest readback passed | Read-only mount: manifest readback passed, write refused. Default mount: one write on a clone survived native remount; `e2fsck -fn` clean | More seeds, 10.9 guest, full E6 acceptance |
| ext4 `bigalloc`, 16 KiB clusters | Read-only mount and `e2fsck -fn` clean; manifest readback passed | Read-only mount: manifest readback passed, write refused. Default mount: one write on a clone survived native remount; `e2fsck -fn` clean | More cluster sizes, 10.9 guest, full E6 acceptance |
| ext3 `has_journal`, inode 8 | Native read-only mount, maker manifest and `e2fsck -fn` clean | Pinned linuxfs ext4 driver read-only mounted the ext3 image, matched manifest, refused new-file write with EROFS; image unchanged, checker clean | Journal replay/write test, current build, 10.9 guest, full matrix |
| ext2, no journal or ext4-only bits | Native read-only mount, maker manifest and `e2fsck -fn` clean | Pinned linuxfs ext4 driver read-only mounted the ext2 image, matched manifest, refused new-file write with EROFS; image unchanged, checker clean | RW return-to-maker test, current build, 10.9 guest, full matrix |
| Btrfs zstd file extents | Native maker, 42 contiguous target-inode zstd extents, read-only manifest and `btrfs check --readonly` clean | Pinned linuxfs Btrfs read-only mount matched manifest, refused new-file write with EROFS; image unchanged, checker clean | RW return-to-maker, Btrfs multi-device/RAID/subvolume/free-space variants, current build, 10.9 guest |

The linuxfs trial used `/shared/e1-bdcc838/lklfuse` from the read-only
`linuxfs-gate0-work` volume. Its SHA-256 was
`fcb4071889e950e36fe04c8563c0d3a03133df13d765c7f619b5a0d4ee1d61c9`.
The build directory's `patches.sum` was
`9a79125dc58beea25a662c5a6eb422369b7da6f4d1f8f9316a36252a37862b83`.
Its `pin` recorded LKL commit `276e63de237518350ec16a2773e138a2d1dd3ff2`.
These identify this measured binary, not a current-build result.

## `metadata_csum_seed` read-only trial

The maker command `python3 -B /src/tests/lib/e6-linux-maker.py --variant
metadata_csum_seed /work/maker` returned a recipe-hashed artifact under
`/work/maker`. `dumpe2fs -h disk.img` printed a `Filesystem features:` line
containing `metadata_csum_seed` and `Checksum seed: 0x42ab144d`. The native
script `tests/lib/e6-linux-native.sh` mounted it read-only, matched the maker
manifest including file bytes, times, and xattrs, and returned zero from
`e2fsck -fn` before and after. That bounded maker measurement ran under
`big-job --cpus 1 --minutes 3` in `linuxfs-gate0-host` with
`linuxfs-e6-csum-work:/work` and this source worktree at `/src:ro`.

The first focused trial at `/work/e6-csum-trial-v1` was diagnostic: it checked
`e2fsck -fn` status but could accept a zero status with an unresolved `Fix?
no` prompt. Synthetic checker controls reproduced that false green for both
the maker-side and post-FUSE checks. The final code pins `LC_ALL=C` and rejects
such prompts as well as nonzero status. The revised-source command was:

```sh
/Users/schmonz/Documents/code/trees/mavergreen-shipyard/.superpowers/tools/big-job --cpus 1 --minutes 6 --name 'E6: checksum seed locale-pinned retest' -- docker run --rm --privileged --device /dev/fuse --security-opt apparmor=unconfined -v linuxfs-e6-csum-work:/work -v linuxfs-gate0-work:/shared:ro -v /Users/schmonz/.paseo/worktrees/2arw6mld/suite-e6-metadata-csum-mount:/src:ro -e TMPDIR=/work linuxfs-gate0-host sh /src/tests/e6-linux-csum-mount-test.sh /shared/e1-bdcc838/lklfuse /work/e6-csum-trial-v5
```

It printed `ok 1` through `ok 4`, `1..4`, exit 0. A fake checker returning
zero with `Fix? no` was rejected before the native mount, and another staged
at the post-FUSE check was rejected there. A fake binary exited zero without
mounting and the trial refused it with `FUSE mount did not become ready`.
The final maker image's `dumpe2fs -h` log showed `metadata_csum_seed` and
`Checksum seed: 0x46b74a18`. The pinned linuxfs binary mounted it read-only;
`e6-native-readback.py` printed `manifest matches mounted files, times, and
xattrs`; new-file creation returned `EROFS`; the image SHA-256 remained
`2eb22979a4dafc5980d47a38e49ced7237183c7ec5f9aeb1bbb8b1bfc87e0a9c`;
and final `e2fsck -fn` exited 0 without an unresolved prompt. Retained
per-command logs, result JSON and `replay.sh` are in
`linuxfs-e6-csum-work:/work/e6-csum-trial-v5/{fake-trial,post-unresolved,real-trial}`.
The real trial's result records binary SHA-256
`fcb4071889e950e36fe04c8563c0d3a03133df13d765c7f619b5a0d4ee1d61c9`
and trial source SHA-256
`c7b0b9afb4c01babf243b4996e59cb5aea4a7240d23429407454dd826d5e55fc`.
Running its `replay.sh` under `big-job --cpus 1 --minutes 4` exited 0 and
created another passing evidence directory at
`/work/e6-csum-trial-v5/real-trial/replay.E3zQjc`.
After the shared native checker changed, `big-job --cpus 1 --minutes 6` ran
`sh /src/tests/e6-linux-maker-test.sh` from this worktree with
`linuxfs-e6-maker-work:/work`; it printed `ok 1` through `ok 11`, `1..11`,
exit 0 across the existing maker, inline-data and bigalloc controls.
This is one pinned RO fixture trial, not a current-build or eight-filesystem
feature-matrix result.

## Ext3 journal variant

The ext3 maker variant runs `mkfs.ext3 -q -F -d SOURCE disk.img` on a
128 MiB image with the same manifest fields as the ext4 fixtures. Native
`dumpe2fs -h` printed `has_journal`, `Journal inode: 8`, and no ext4-only
`extent`, `64bit`, or `metadata_csum` feature. Native `mount -o loop,ro`
matched the file set, bytes, times, and xattrs in the maker manifest;
`LC_ALL=C e2fsck -fn` exited zero with no unresolved prompt before and
after. The exact focused command was:

```sh
/Users/schmonz/Documents/code/trees/mavergreen-shipyard/.superpowers/tools/big-job --cpus 1 --minutes 6 --name 'E6: ext3 journal impostor controls' -- docker run --rm --privileged --device /dev/fuse --security-opt apparmor=unconfined -v linuxfs-e6-ext3-work:/work -v linuxfs-gate0-work:/shared:ro -v /Users/schmonz/.paseo/worktrees/2arw6mld/suite-e6-ext3-journal:/src:ro -e TMPDIR=/work linuxfs-gate0-host sh /src/tests/e6-linux-ext3-mount-test.sh /shared/e1-bdcc838/lklfuse /work/e6-ext3-v3
```

It printed `ok 1` through `ok 4`, `1..4`, exit 0. Substituting an ext2
image was refused for missing `has_journal`; substituting an ext4 image
whose journal bit was present was refused for ext4-only features. The pinned
`lklfuse` binary (SHA-256
`fcb4071889e950e36fe04c8563c0d3a03133df13d765c7f619b5a0d4ee1d61c9`)
used `type=ext4,ro` to read the ext3 on-disk image; independent manifest
readback passed, a new-file write returned EROFS, image SHA-256 stayed
`dad22d665dc008e42c6e7ec9c5f839b9feb9532a6b363b1f68df288595710895`,
and post-FUSE checker was clean. The result records trial source SHA-256
`8b6fbe6723ec30b0a325f005370f333f8d8bfa96c00536cb3c997659d776c3a4`.
The retained logs, result, artifact and replay script are in
`linuxfs-e6-ext3-work:/work/e6-ext3-v3`; replay itself was run green under
`big-job --cpus 1 --minutes 4` into `real-trial/replay.P7iAeO`.

The shared csum trial still passed `1..4` on this source after adding the
ext3 variant, and `tests/e6-linux-maker-test.sh` passed `1..11` for the
older maker variants under `big-job`. This is one pinned RO variant check;
journal replay, read-write return-to-maker, current-build, guest and full
feature-matrix acceptance remain OPEN.

A later review found that the three-bit ext3 exclusion list accepted an
unmeasured `orphan_file` feature token. A planted native header and a
second-call trial header were both accepted by the old checks (RED).
The ext2 follow-up branch requires the exact measured ext3 feature tokens
`has_journal ext_attr resize_inode dir_index filetype sparse_super large_file`
and journal inode 8. Its revised-source focused ext3 run printed `1..6`
all ok, and its replay passed in `linuxfs-e6-ext3-work:/ext3/e6-ext3-v4`.
That result records image SHA-256
`ae2243076931ae569a4c2621b128b66683151cb5db02a3e4c5e276397d9d1656`
and trial source SHA-256
`7d9e5f5962f60adbf16c3a32f6328e4185941f5e8634a26f8161c78acc23a514`.
The earlier v3 result remains diagnostic for this feature-set invariant.

## Ext2 basic variant

The ext2 maker runs `mkfs.ext2 -q -F -d SOURCE disk.img` on a 128 MiB
image. `dumpe2fs -h` printed `ext_attr resize_inode dir_index filetype
sparse_super large_file`, with no journal inode. Native loop mount matched
the maker manifest's file set, bytes, times, and xattrs. `LC_ALL=C
e2fsck -fn` exited zero with no unresolved prompt before and after.
The exact revised-source focused command was:

```sh
/Users/schmonz/Documents/code/trees/mavergreen-shipyard/.superpowers/tools/big-job --cpus 1 --minutes 10 --name 'E6: ext2 and ext3 exact-header trials' -- docker run --rm --privileged --device /dev/fuse --security-opt apparmor=unconfined -v linuxfs-e6-ext2-work:/ext2 -v linuxfs-e6-ext3-work:/ext3 -v linuxfs-gate0-work:/shared:ro -v /Users/schmonz/.paseo/worktrees/2arw6mld/suite-e6-ext2-basic:/src:ro -e TMPDIR=/ext2 linuxfs-gate0-host sh -c 'sh /src/tests/e6-linux-ext2-mount-test.sh /shared/e1-bdcc838/lklfuse /ext2/e6-ext2-v4 && sh /src/tests/e6-linux-ext3-mount-test.sh /shared/e1-bdcc838/lklfuse /ext3/e6-ext3-v4'
```

It printed ext2 `ok 1` through `ok 7`, `1..7`, and ext3 `ok 1` through
`ok 6`, `1..6`, exit 0. An ext3 journal image and an ext4 image made
with its journal disabled were rejected for differing from the exact ext2
feature set. Planted native and trial headers with `orphan_file`, plus a
missing feature line, were rejected; the native extra-token and missing-line
controls were RED under the old ext2 check. The pinned `lklfuse` binary SHA-256 was
`fcb4071889e950e36fe04c8563c0d3a03133df13d765c7f619b5a0d4ee1d61c9`.
Its `type=ext4,ro` mount matched the manifest, a new-file write returned
EROFS, image SHA-256 stayed
`a8533d917949de64c44eb45b4e6eb7c74262ac3f2d79ff2096dacb93b279a42f`,
and post-FUSE checker passed. Trial source SHA-256 was
`7d9e5f5962f60adbf16c3a32f6328e4185941f5e8634a26f8161c78acc23a514`.
Logs, result, artifact, and replay script are retained in
`linuxfs-e6-ext2-work:/ext2/e6-ext2-v4`. The replay ran green under
`big-job --cpus 1 --minutes 8` into `real-trial/replay.WHnQ4o`.

The same replay big-job run passed csum 1..4 and shared maker 1..11
on this source. This is one pinned read-only format check; RW
return-to-maker, current-build, 10.9 guest, and full feature-matrix
acceptance remain OPEN.

## Observed commands and output

### Btrfs zstd file extents

The Linux 5.15.112 Docker kernel mounted a 256 MiB Btrfs image natively.
The maker used `mkfs.btrfs -f`, then a native loop mount with
`compress=zstd` to write `payload/compressible.bin`, its mtime and xattr.
`btrfs inspect-internal dump-tree -t 5` linked that name's inode to 42
contiguous `EXTENT_DATA` records, each `extent compression 3 (zstd)` with
physical bytes below logical bytes. The native read-only mount matched the
maker manifest (file set, bytes, mtime and xattr); `btrfs check --readonly`
exited zero with one `no error found` summary before and after. The focused
command was:

```sh
/Users/schmonz/Documents/code/trees/mavergreen-shipyard/.superpowers/tools/big-job --cpus 1 --minutes 10 --name 'E6: Btrfs zstd final checker v8' -- docker run --rm --privileged --device /dev/fuse --security-opt apparmor=unconfined -v linuxfs-e6-btrfs-zstd-work:/work -v linuxfs-gate0-work:/shared:ro -v /Users/schmonz/.paseo/worktrees/2arw6mld/suite-e6-btrfs-zstd:/src:ro -e TMPDIR=/work linuxfs-gate0-host sh /src/tests/e6-btrfs-zstd-test.sh /shared/e1-bdcc838/lklfuse /work/e6-btrfs-zstd-v8
```

It printed `ok 1` through `ok 6`, `1..6`, exit 0. A clone was defragmented
with zlib; it still passed the maker manifest's native byte/time/xattr
readback and its own checker, but the zstd inode proof refused it. A
poisoned cached manifest with duplicate JSON keys was first accepted by
the maker (RED), then rejected; a fake daemon exiting without mounting
also stayed RED and retained replay evidence. A synthetic rc0 checker log
with `Fix? no` was RED before the checker parser fix and GREEN afterward.
Later planted contradictory zstd/zlib and duplicate extent-length lines
were RED until each field was required exactly once. A rc0 checker log
with `3 errors found` was also RED before the parser rejected plural
errors, warnings and corruption. These 14 focused proof controls now pass.
The earlier v6 and v7 mounted passes are diagnostic for those parser
invariants; this v8 trial uses the revised source.

The pinned `lklfuse` binary SHA-256 was
`fcb4071889e950e36fe04c8563c0d3a03133df13d765c7f619b5a0d4ee1d61c9`.
Its `type=btrfs,ro` mount matched the manifest, returned EROFS for a new
file, left the image SHA-256 unchanged at
`6bbbdff93da4b707fed250bdfa7c3eec36d15a4c1a20835611b6bb516b97414d`,
and passed the post-FUSE native checker. The result records manifest
SHA-256 `d48db731613dc51d943b77ff72939832cfd85ed38363d66f1766e2573ce0c022`
and trial source SHA-256
`0ce26d48ff5dbc9a74abef467847ea58487f158054c77f505987dd8d1cfd9430`.
Evidence is retained in Docker volume `linuxfs-e6-btrfs-zstd-work` at
`/work/e6-btrfs-zstd-v8`. Its `fuse/replay.sh` ran through
`big-job --cpus 1 --minutes 5` and exited 0; the replay result at
`/work/e6-btrfs-zstd-v8/fuse/replay.qiYAAe/result.json` says `passed`
with the same source, binary, manifest and unchanged image SHA-256s.
Only this pinned RO fixture is measured. RW return-to-maker, current
product build, 10.9 guest and full Btrfs feature matrix remain OPEN.


`mkfs.ext4 -q -F -O inline_data -d SOURCE disk.img` returned 0.
`dumpe2fs -h disk.img` printed `Filesystem state: clean` and a
`Filesystem features:` line containing `inline_data`.
`debugfs -R 'stat /payload/tiny.txt' disk.img` printed:

```text
Inode: 14   Type: regular    Mode:  0644   Flags: 0x10000000
User:     0   Group:     0   Project:     0   Size: 16
Links: 1   Blockcount: 0
Size of inline data: 60
```

`tests/lib/e6-linux-native.sh ARTIFACT` used `e2fsck -fn`,
`mount -o loop,ro`, `tests/lib/e6-native-readback.py`, `umount`, and another
`e2fsck -fn`. The exact bounded control invocation was:

```sh
/Users/schmonz/Documents/code/trees/mavergreen-shipyard/.superpowers/tools/big-job --cpus 1 --minutes 5 --name 'E6: inline inode negative control' -- docker run --rm --privileged -v linuxfs-e6-maker-work:/work -v /Users/schmonz/.paseo/worktrees/2arw6mld/suite-foreign-inline:/src:ro -e TMPDIR=/work linuxfs-gate0-host sh /src/tests/e6-linux-maker-test.sh
```

It printed `ok 1` through `ok 8` and `1..8`, including changed inline
bytes and a non-inline inode detected red, and exited 0. The non-inline
control used a 4096-byte file of nonzero `X` bytes on a filesystem whose
`inline_data` feature bit was still present. `debugfs -R 'stat /payload/tiny.txt'`
printed `Flags: 0x80000` and `Blockcount: 8`, with no `Size of inline data`.
An earlier all-zero 4096-byte control had `Flags: 0x10000000`,
`Blockcount: 0`, and `Size of inline data: 60`; its sparse zero tail left
the inode inline and the focused test correctly failed. The image was
`/work/e6-inline/ext4-inline-data-de59e791e0a58bd2e0ce73be736af5994e1acc69a58da433ced685f0fa5a8eae/disk.img`.

On the original image, these commands ran in a privileged
`linuxfs-gate0-host` container with `linuxfs-e6-maker-work:/work` and
`linuxfs-gate0-work:/shared:ro`, under `big-job --cpus 1 --minutes 4`:

```sh
artifact=$(python3 -B /src/tests/lib/e6-linux-maker.py --variant inline_data /work/e6-inline)
mnt=/work/e6-inline/mnt
/shared/e1-bdcc838/lklfuse -f -o type=ext4,ro "$artifact/disk.img" "$mnt" >/work/e6-inline/lkl.log 2>&1 &
python3 -B /src/tests/lib/e6-native-readback.py "$mnt" "$artifact/manifest.json"
touch "$mnt/should-refuse" 2>/work/e6-inline/write.err
fusermount3 -u "$mnt"
e2fsck -fn "$artifact/disk.img"
```

The readback printed `E6 native readback: manifest matches mounted files,
times, and xattrs`; `touch` failed with `Read-only file system`;
`e2fsck -fn` exited 0. The run waited for `/proc/mounts` before readback
and for the lklfuse process after unmount.

On a copy, the following commands ran under the same container and
`big-job` arrangement:

```sh
cp "$artifact/disk.img" /work/e6-inline/rw-copy.img
/shared/e1-bdcc838/lklfuse -f -o type=ext4 /work/e6-inline/rw-copy.img "$mnt" >/work/e6-inline/lkl-rw.log 2>&1 &
test "$(cat "$mnt/payload/tiny.txt")" = tiny-inline-file
printf linuxfs-written > "$mnt/after.txt"
sync
fusermount3 -u "$mnt"
e2fsck -fn /work/e6-inline/rw-copy.img
mount -o loop,ro /work/e6-inline/rw-copy.img "$mnt"
test "$(cat "$mnt/payload/tiny.txt")" = tiny-inline-file
test "$(cat "$mnt/after.txt")" = linuxfs-written
umount "$mnt"
```

The run waited for `/proc/mounts` and process exit at each FUSE mount.
All commands above returned 0, and the job printed `linuxfs rw mount,
write, native survivor readback, and e2fsck passed`. This is one measured
clone trial.

## `bigalloc` 16 KiB trial

The maker ran `mkfs.ext4 -q -F -O bigalloc -C 16384 -d SOURCE disk.img`
on a 128 MiB image. The exact maker artifact path was
`/work/e6-bigalloc/ext4-bigalloc-16k-518a0549f3655b99c2471682741adb2a165aefba7be54ef6889cbc8c4847ce54`.
`dumpe2fs -h disk.img` printed `Filesystem state: clean`, a features
line containing `bigalloc`, `Block size: 1024`, and `Cluster size: 16384`.
`debugfs -R 'stat /payload/probe.txt' disk.img` printed `Size: 14`,
`Flags: 0x80000`, and `Blockcount: 32`: one 16 KiB allocation for the
14-byte file. `e2fsck -fn disk.img` exited 0; `mount -o loop,ro disk.img
MNT` read `bigalloc-probe` from that path.

The exact bounded control invocation was:

```sh
/Users/schmonz/Documents/code/trees/mavergreen-shipyard/.superpowers/tools/big-job --cpus 1 --minutes 5 --name 'E6: bigalloc control cleanup check' -- docker run --rm --privileged -v linuxfs-e6-maker-work:/work -v /Users/schmonz/.paseo/worktrees/2arw6mld/suite-foreign-bigalloc:/src:ro -e TMPDIR=/work linuxfs-gate0-host sh /src/tests/e6-linux-maker-test.sh
```

It printed `ok 1` through `ok 11` and `1..11`, then exited 0. The
control made a clean second image with the `bigalloc` bit and 32768-byte
clusters; `e6-linux-native.sh` refused it with `wrong bigalloc cluster
size`. Another clone with changed `payload/probe.txt` bytes was refused
with `content differs: payload/probe.txt`.

The final maker artifact was also checked through the same pinned
`/shared/e1-bdcc838/lklfuse` binary as above. Its read-only command was
`lklfuse -f -o type=ext4,ro "$artifact/disk.img" "$mnt"`; the independent
readback command was `python3 -B /src/tests/lib/e6-native-readback.py
"$mnt" "$artifact/manifest.json"`. Readback printed `E6 native readback:
manifest matches mounted files, times, and xattrs`; `touch "$mnt/no"`
printed `Read-only file system`; after `fusermount3 -u`, `e2fsck -fn
"$artifact/disk.img"` exited 0. The job waited for `/proc/mounts` and
the FUSE process before and after each mount.

On a copy made with `cp "$artifact/disk.img"
/work/e6-bigalloc/rw-copy.img`, `lklfuse -f -o type=ext4
/work/e6-bigalloc/rw-copy.img "$mnt"` mounted. `printf
maker-return-data > "$mnt/after.txt"` and `sync` returned 0. After
`fusermount3 -u`, `e2fsck -fn /work/e6-bigalloc/rw-copy.img` exited 0.
Native `mount -o loop,ro /work/e6-bigalloc/rw-copy.img "$mnt"` read
`bigalloc-probe` and `maker-return-data` from the original and new
paths; `os.getxattr` returned `b'linux'` and `st_mtime_ns` equaled
`1700000000000000000` for the original. The bounded job printed
`pinned linuxfs bigalloc fixture RO manifest and RW clone native survivor
passed`. This is one measured clone trial, not a full E6 acceptance run.

After review, the test's cleanup order was changed so a failed mountpoint removal
keeps the trial evidence. The final code was rerun with
`big-job --cpus 1 --minutes 5 --name 'linuxfs E6: cleanup review retest' --
docker run --rm --privileged -v linuxfs-e6-maker-work:/work
-v /Users/schmonz/.paseo/worktrees/2arw6mld/suite-foreign-bigalloc:/src:ro
-e TMPDIR=/work linuxfs-gate0-host sh /src/tests/e6-linux-maker-test.sh`.
It exited 0 with `ok 1` through `ok 11` and `1..11`.
