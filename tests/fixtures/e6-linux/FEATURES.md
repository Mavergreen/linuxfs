# E6 Linux maker feature evidence

Measured 2026-12-29 in `linuxfs-gate0-host` (e2fsprogs 1.47.2), using the
isolated `linuxfs-e6-maker-work` Docker volume. Mount runs were admitted by
`mavergreen-shipyard/.superpowers/tools/big-job --cpus 1 --minutes 4`.

| Maker variant | Kernel native outcome | linuxfs outcome | Remaining |
| --- | --- | --- | --- |
| ext4 `metadata_csum_seed` | Read-only mount and `e2fsck -fn` clean; manifest readback passed | UNVERIFIED in this slice | Full feature matrix and return-to-maker write check |
| ext4 `inline_data` | Read-only mount and `e2fsck -fn` clean; manifest readback passed | Read-only mount: manifest readback passed, write refused. Default mount: one write on a clone survived native remount; `e2fsck -fn` clean | More seeds, 10.9 guest, full E6 acceptance |
| ext4 `bigalloc`, 16 KiB clusters | Read-only mount and `e2fsck -fn` clean; manifest readback passed | Read-only mount: manifest readback passed, write refused. Default mount: one write on a clone survived native remount; `e2fsck -fn` clean | More cluster sizes, 10.9 guest, full E6 acceptance |

The linuxfs trial used `/shared/e1-bdcc838/lklfuse` from the read-only
`linuxfs-gate0-work` volume. Its SHA-256 was
`fcb4071889e950e36fe04c8563c0d3a03133df13d765c7f619b5a0d4ee1d61c9`.
The build directory's `patches.sum` was
`9a79125dc58beea25a662c5a6eb422369b7da6f4d1f8f9316a36252a37862b83`.
Its `pin` recorded LKL commit `276e63de237518350ec16a2773e138a2d1dd3ff2`.
These identify this measured binary, not a current-build result.

## Observed commands and output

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
