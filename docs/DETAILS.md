# linuxfs in detail

The technical side of [the README](../README.md): how disks are mounted, by whom, and what that changes.

## How disks are mounted

Disks are recognised and mounted by the Mac itself (DiskArbitration), through filesystem bundles this installs in
`/System/Library/Filesystems`, so they appear in Disk Utility and `diskutil` like any other, and they mount even
before anyone logs in, once the Mac is told to mount disks without a login (10.9 has no setting for it in the
interface: `sudo defaults write /Library/Preferences/SystemConfiguration/autodiskmount AutomountDisksWithoutUserLogin
-bool true`); such a disk is mounted by root and served by an unprivileged `_linuxfs` user, and is open to every user. `diskutil mount`, `diskutil unmount` and `diskutil eject` work as usual.

Get Info's Format says what the volume is: "Linux ext4 (linuxfs)", "Windows NTFS (linuxfs)", "Linux btrfs (linuxfs)",
"Linux XFS (linuxfs)", "Linux F2FS (linuxfs)" or "APFS (linuxfs)". The bundles are named `macfuse_ext4.fs`, `macfuse_ntfs.fs`,
`macfuse_btrfs.fs`, `macfuse_xfs.fs`, `macfuse_f2fs.fs` and `macfuse_apfs.fs`.

Testers who installed an earlier build, which named the bundles `linuxfs_<fs>.fs`, clean up once, as root, after installing
this one: `rm -rf /System/Library/Filesystems/linuxfs_{ext4,ntfs,btrfs,xfs,f2fs,apfs}.fs`, then delete the `/etc/fstab` lines
that name an old bundle (`linuxfs_ext4`, `linuxfs_ntfs` and so on; leave any other line, even one ending `# linuxfs`).
Nothing migrates them.

Mounting before login runs macFUSE as root, so it needs install paths only root can write: `mount_macfuse` (reached through
`/Library/Filesystems/macfuse.fs`), macFUSE's manifest and `/usr/local/lib/libfuse3.4.dylib`, and every directory and symlink on the way to
them, must be root's and not writable by a user (a group-writable directory is fine only for group wheel; a sticky directory is fine). A Mac
whose `/usr/local` tree is user-writable (an old Homebrew does that) refuses before login. To see why, run
`grep linuxfs-mount /var/log/system.log`: the line reads `refused: macFUSE's install path is writable by a user`. Fix it with
`sudo chown -R root:wheel /usr/local/mavergreen /usr/local/lib/libfuse3.4.dylib` and `sudo chmod go-w /usr/local`, or mount after login.

For a disk, `linuxfs mount DEVICE` is `diskutil mount` plus the options `--ro` and `--password-stdin`; the options for
image files (a mount point, `--linux-ids`, `--tier2`, `-o`) are not for disks. Everything else about a disk is set
with `linuxfs prefs`.

### Block size

Every linuxfs volume, however it is mounted, has macFUSE's `blocksize` at 4096, and lklfuse tells the Mac to read and write
64 KiB at a time (`stat -f %k` says 65536 for every file), so a large file moves in few requests. A volume's capacity and
free space (`df`, Finder) and a file's size on disk (`du`) are the filesystem's own.

`linuxfs mount IMAGE -o blocksize=N` takes only 512, 1024, 2048 or 4096, because a larger one corrupts files. Any other use of the
word in `-o` is refused, and so is a backslash, except before a comma inside `opts=` (`opts=noatime\,nodiratime`). macFUSE's
kernel extension divides each request's offset by its blocksize and drops the remainder. A read or write that begins inside a
larger block goes to the block's start, and nothing reports an error.

**linuxfs 6.12.0.20260928-mavericks.4 (November 30, 2026, US time) to 6.18.0.20261220-mavericks.8 mounted every volume with
`blocksize=65536`, so they had this fault.** Writing a whole new file from its start, or reading one whole, was right in the
tests' traces. Changing part of a file already on the disk, or reading from its middle, could go wrong: databases, disk
images, archives updated in place. For a file changed on a linuxfs volume by one of those versions, or copied off one:

1. Read it again with this version, or on Linux. A file that only read wrong is still right on the disk.
2. If it is wrong there too, restore it from a backup. The bytes written to the wrong place cannot be put back.

What was measured, with macFUSE 5.5.0-mavericks.33 on 10.9.5 (`tests/data-integrity.sh` on disk images mounted
by `linuxfs mount`; each filesystem has about 150 test files and names):

| | `blocksize=65536` (before) | `blocksize=4096` alone | now |
| --- | --- | --- | --- |
| A read of 4096 bytes at 20480 reaches lklfuse at | 0 | 20480 | 20480 |
| Entries wrong after a remount, on each of eight filesystems | 102 or 103 | 0 | 0 |
| ext4: write, MiB/s (three runs) | 219, 232, 237 | 31, 38, 41 | 190, 193, 207 |
| ext4: read, MiB/s (three runs) | 371, 391, 441 | 56, 82, 126 | 370, 383, 393 |

One thing is still open: in a test, a file renamed on NTFS was not whole on the disk 30 seconds later, though the program had asked
for that with `fsync`; after 45 seconds it was. Eject a Windows disk before unplugging it.

## Erase formatters

**Back up the entire disk before using Erase.** A failed format can leave a
partially written filesystem. Disk Utility may also repartition the disk or
clear data before linuxfs gets control. For ext4, NTFS, F2FS and XFS, once a target
passes the safety checks, linuxfs zeroes the old volume's signature regions
before the formatter's own size and geometry checks run; if the formatter then
rejects the target, the old volume no longer mounts. btrfs checks the target
before it writes anything. A target smaller than its filesystem's minimum in the
table below is refused with that minimum, before anything is written. Erase
provides no secure deletion guarantee.

| Disk Utility format | Supported schemes & partition type | Advertised partition size |
| --- | --- | --- |
| Linux ext4 (linuxfs) | GPT (Basic Data), MBR (`0x83` / `Linux`), APM (`Apple_UNIX_SVR2`), partitionless | 16 MiB to 16 TiB |
| Windows NTFS (linuxfs) | GPT (`Microsoft Basic Data`), MBR, APM, partitionless | 16 MiB to 16 TiB |
| Linux F2FS (linuxfs) | GPT (Basic Data), MBR (`0x83` / `Linux`), APM (`Apple_UNIX_SVR2`), partitionless | 128 MiB to 5 TiB (linuxfs mounts no bigger F2FS) |
| Linux XFS (linuxfs) | GPT (Basic Data), MBR (`0x83` / `Linux`), APM (`Apple_UNIX_SVR2`), partitionless | 300 MiB (`mkfs.xfs`'s own minimum) to 16 TiB |
| Linux btrfs (linuxfs) | GPT (Basic Data), MBR (`0x83` / `Linux`), APM (`Apple_UNIX_SVR2`), partitionless | 268,394,496 bytes to 16 TiB |
| APFS (linuxfs) | GPT only (`Apple APFS`) | 268,394,496 bytes to 16 TiB |

`ext4`, `F2FS`, `XFS` and `btrfs` register `FSFormatContentMask=Linux`; Mavericks
maps `Linux` to Basic Data on GPT (still probed and mounted by `linuxfs` and
Linux), `0x83` (`Linux`) on MBR, and `Apple_UNIX_SVR2` on APM (the type Linux
uses on APM disks; `linuxfs` probes it). The table gives the limits
registered with Mavericks. Individual formatters may
reject a device within those limits. For Verify and
Repair, see [First Aid](#first-aid).

### Volume naming and MIP

linuxfs requires [MIP](https://mavericksforever.com) (`mavericksforever.com`); its
installer refuses a volume without `/usr/share/mip/loader.dylib`, leaving any installed
linuxfs as it was. Without MIP, Mavericks' DiskManagement takes a third-party
filesystem's volume name only as 1–11 printable uppercase ASCII characters without
spaces (its `isValidName`: "RNext4 does not appear to be a valid volume name for its
file system", run 51655137938), and nothing in a filesystem bundle can change that.
linuxfs installs `LinuxFSDiskUtility.bundle` into `/usr/share/mip/Bundles/`, which
MIP loads into Disk Utility, without modifying Apple binaries on disk.

With MIP installed, Disk Utility, the formatters and a rename (below) take the same names, which linuxfs shows exactly as
typed (one rule set, `fsrules_label_ok` in `tools/fsrules.c`):

| Format (`diskutil` identifier) | Maximum name length | Disallowed characters |
| --- | --- | --- |
| `ext4` | 16 UTF-8 bytes | the common set |
| `NTFS-linuxfs` | 32 UTF-16 code units | the common set, and `" * < > ? \|` |
| `F2FS` | 255 UTF-16 code units, 200 characters | the common set |
| `XFS` | 12 UTF-8 bytes | the common set |
| `btrfs` | 255 UTF-8 bytes, 200 characters | the common set |
| `APFS` | 255 UTF-8 bytes, 200 characters | the common set |

The common set: NUL, control characters and DEL, `/ : , = \`, and a leading `.`. linuxfs's mount shows any of those
differently (`-` for the five characters, the dot dropped) and cuts a name at 200 characters, so none is taken. A volume
made elsewhere keeps whatever label it has; only how the Mac shows it changes.

`diskutil` on the command line (`diskutil eraseDisk` / `diskutil eraseVolume`)
keeps DiskManagement's 1–11 uppercase rule (with MIP installed: measured for `diskutil rename`
by `tests/smoke-mavericks.sh` `da_rename_refused`, UNVERIFIED for erase); invoking a bundle's `newfs_linuxfs_<fs>` wrapper
directly uses the native rules above (with `LC_ALL=C` UTF-8 handling).

### Storage admission and safety checks

The formatters accept any non-system `IOBlockStorageDriver` /
`IOBlockStorageDevice` transport (USB, Thunderbolt, FireWire, SD, internal
SATA/AHCI, NVMe, and disk images) with 512-byte to 4096-byte power-of-2 logical
and physical sectors (falling back to the logical sector size when a driver
returns `ENOTTY` or `ENOTSUP` for physical sector size). `ext4`, `NTFS-linuxfs`,
`F2FS`, `XFS` and `btrfs` accept GPT, MBR, Apple Partition Map (APM), and
partitionless whole disks; `APFS` requires a GPT partition.

Before writing, the native safety gate checks the live IORegistry media
identity, mount table (including CoreStorage / FileVault 2, AppleRAID, and
AppleLVM backing extents), startup volume (`/`) overlap, sibling partition
overlaps, leaf status (refusing whole disks that contain partitions), and GPT
metadata bounds. A separate unmounted data partition on the same physical disk
as `/` is allowed; `/` and the whole disk containing `/` are refused with an
explanation on `stderr`.

The gate acquires an exclusive descriptor (`O_EXLOCK`), retrying briefly (up to
15 retries at 100 ms intervals, 16 attempts total) if DiskArbitration or a filesystem prober holds
a transient probe open right after unmount or repartitioning. If Erase reports
“Resource busy” or refuses the target, stop and inspect the disk and its
partitions rather than forcing the operation; Disk Utility may already have
changed the partition map.

### ext4, NTFS and F2FS

To replace a volume, select its partition under the disk and verify the name in
the confirmation dialog. For the command line, the format identifiers are
`ext4`, `NTFS-linuxfs` and `F2FS`. The NTFS adapter
leaves `NTFSTakeover` unchanged (on by default: linuxfs mounts the new
volume when its disk is removable). F2FS uses one device with discard disabled (`-t 0`). Before the
formatter writes, linuxfs zeroes the same stale superblock regions as the APFS
and Btrfs formatters (below), so an old Btrfs volume cannot outlive the format
and be mounted in place of the new one.

`mkntfs` too writes through the raw disk node, for the reason measured under XFS below: on the block node, writes to a
disk that had gone away succeeded. linuxfs patches it to write whole sectors, and its log and
bitmap 1 MiB at a time instead of 4 KiB, to end at once with "the disk has read or
write errors" when a read, write, flush or close fails, and to end with the same `DKIOCSYNCHRONIZECACHE` as XFS, with the
same exceptions (`tests/ntfs-format-test.sh` fails each call in turn). Unpatched, it exits 0 when its backup boot sector
cannot be written.

### XFS

The format identifier is `XFS`. `mkfs.xfs` 7.3.0 turns on features newer than Linux 6.1 by default, so linuxfs
names each one and makes what Linux 6.1 made by default (xfsprogs' own `mkfs/lts_6.1.conf`): `crc`, `finobt`, `sparse`,
`reflink`, `inobtcount` and `bigtime`, without `rmapbt`, `nrext64`, `exchange`, `parent` or `metadir`. Which older
distributions mount it is UNVERIFIED. There is no external log or realtime device, and no discard.

`mkfs.xfs` writes through the raw disk node, and a read, write or flush that fails ends it at once with "the disk has read
or write errors" (`tests/xfs-format-test.sh` fails every read and flush, a sample of the writes and the last write, one at a time). Measured on 10.9.5 with a disk that went away after 5 of
60 writes: on the block node the other 55 and `fsync` reported success and only `DKIOCSYNCHRONIZECACHE` failed; on the raw
node the 55 failed. So the format also ends with a `DKIOCSYNCHRONIZECACHE`, and its failure fails the format, except
`ENOTTY`, `ENOTSUP` and `EOPNOTSUPP` from a disk, which are taken to mean that the disk lacks the command. Which errors real
disks give is UNVERIFIED: one that has a cache and answers so would lose a failed flush. A disk under 300 MiB is refused
before anything on it is changed. It writes the whole log (64 MiB on a small volume), so it takes longer than
the others. Volumes larger than CI's 640 MiB disks are UNVERIFIED.

### APFS Erase

**APFS (linuxfs)** formats blank or non-blank GPT partitions with 512-byte to
4096-byte power-of-2 sectors and a size divisible by 4096 (from 268,394,496 bytes
to 16 TiB). It creates one container with one unencrypted volume. It cannot erase
a volume inside an existing container, resize a container, or create encrypted or
Fusion volumes. An existing APFS container can hold multiple volumes and snapshots.

Before writing, the formatter zeroes targeted stale superblock regions (first
2 MiB, last 2 MiB, and Btrfs backup windows at 64 MiB and 256 GiB) so prior
filesystem signatures do not confuse DiskArbitration. It builds the container
and volume metadata in memory, replays the ordered journal with flushes on the
held exclusive descriptor, and verifies only the emitted metadata blocks without
scanning the entire partition. Creating a volume leaves `APFSWrite` unchanged
(on by default: the new volume mounts read-write, unless its disk is internal: see
[Volumes that mount read-only](#volumes-that-mount-read-only)).

### Btrfs Erase

**Back up the whole disk before choosing Erase.** Both whole-disk Erase and
partition Erase destroy all files on the target. To replace an existing volume
without repartitioning the disk, select the indented partition under the correct
disk in Disk Utility, verify the confirmation dialog names the intended
partition, or run `diskutil eraseVolume btrfs ARCHIVE /dev/diskNsM`.

Btrfs supports blank or non-blank GPT, MBR, and APM partitions as well as
partitionless whole disks, with 512-byte to 4096-byte power-of-2 sectors, from
268,394,496 bytes through 16 TiB. The filesystem ends at the last whole 4 KiB
of the target (an MBR partition need not be a multiple of 4096). On media whose
physical sectors are 4 KiB, such a partition is still refused; whether 10.9 USB
flash drives report 4 KiB physical sectors is UNVERIFIED. It reformats
directly from any prior filesystem without inspecting the old volume layout:
it clears targeted stale superblock regions first, generates the filesystem in
memory, replays the ordered writes and flushes on the held exclusive descriptor,
and verifies only the emitted metadata ranges without scanning the entire slice.

### Qualification and pre-release physical USB checklist

Mavericks VM CI (`tests/erase-mavericks.sh`) qualifies disk images across GPT,
MBR, and APM, cross-filesystem reformatting, Disk Utility GUI Erase and
Partition with MIP installed, safety refusals, and (when attached) virtual USB
storage, verifying exported images with Linux `fsck`/`blkid`/`apfsck`/`btrfs check`.

Before cutting a release, verify the following on a real Mavericks Mac with a
physical USB flash drive and MIP installed:

1. Disk Utility **Erase** on an existing FAT32/HFS+ partition with a
   lowercase/spaced name (all 6 formats on GPT; ext4, NTFS, F2FS, XFS and Btrfs on
   MBR).
2. Disk Utility **Erase** on the whole USB drive.
3. Disk Utility **Partition** tab creating multiple partitions with mixed
   formats.

### Formatter sources

The version files under `components/` pin the sources and checksums for e2fsprogs,
ntfs-3g, f2fs-tools, xfsprogs, btrfs-progs and apfsprogs. `build/build-formatters.sh` builds
the formatters and the [First Aid](#first-aid) checkers. Each filesystem bundle
includes its upstream license and notices.

## First Aid

Disk Utility's First Aid and `diskutil verifyVolume` / `repairVolume` work on
ext4, NTFS, F2FS, btrfs and APFS volumes. Each bundle's `fsck_macfuse_<fs>` runs the
filesystem's own checker:

| Filesystem | Verify | Repair |
| --- | --- | --- |
| ext4 | `e2fsck -f -n` | `e2fsck -f -y` |
| F2FS | `fsck.f2fs -f --dry-run` | `fsck.f2fs -f -y` |
| NTFS | `ntfsfix -n`, whether the volume is marked dirty, and whether Windows is hibernated on it or has not let go of it: a check of the basics only | `ntfsfix`, only when Verify finds something and Windows has let go of the volume: it fixes basic damage, and `chkdsk` on Windows must finish the job |
| btrfs | `btrfs check --readonly` | Verify again: `btrfs check --repair` is not safe, so for damage use a Linux machine |
| APFS | `apfsck`; not encrypted volumes | Verify again: apfsprogs has no repair, so for damage use OS X 10.13 or later |
| XFS | none yet (below) | none yet (below) |

`fsck_macfuse_<fs>` exits 0 when its checker finds the volume clean or repairs it,
and 8, with a one-line reason, when problems remain or the check could not be done.
Repair on btrfs and APFS runs Verify's checker, which never writes: 0 when it finds
nothing, else 8 and "linuxfs cannot repair it". On 8, Disk
Utility then reports that the disk needs repair. Measured on Linux with the pinned
tools on clean and damaged images (`tests/lib/first-aid-images.sh`):

- `e2fsck -f -n` exits 4 on damage; `-f -y` exits 1 (fixed), after which Verify exits 0.
- `fsck.f2fs -f --dry-run` exits 1 on damage and writes nothing; without `-f`
  it exits 4. `-f -y` exits 1 (fixed). `-n` is not an f2fs option.
- `ntfsfix -n` exits 1 on a damaged `$MFTMirr`; `ntfsfix` fixes it.
- `btrfs check --readonly` and `apfsck` exit 1 on damage.

XFS has no First Aid yet: its bundle names no checker. `xfs_repair` 7.3.0, built for 10.9, dies in its first temporary
file (`SIGBUS` in `mkstemp`), and by its source it fills a block it could not read with zeros and rebuilds over it. Use a
Linux machine.

What a clean result does not cover:

- NTFS: `ntfsfix` looks only at the boot sector and the start of the MFT. Verify
  says so, and never passes a volume Windows left dirty. Repair leaves a healthy
  volume alone. When it does run `ntfsfix`, that marks the volume dirty; linuxfs
  keeps the mark, exits 8, and mounts the volume read-only until `chkdsk` has run.
  If Verify did not finish, or the mark could not be read, Repair changes nothing.
- NTFS with Windows hibernated on it, or shut down with Fast Startup: Repair never
  writes it, and exits 8. linuxfs's `ntfsfix` looks first, through a read-only open,
  at `hiberfil.sys` by the rule [below](#volumes-that-mount-read-only); a file that is
  there and cannot be read counts as hibernated, and when the root directory cannot be
  searched for it (its record or the boot sector is damaged) Repair changes nothing
  either: use `chkdsk`. Upstream's `ntfsfix` emptied the journal of such a volume and set its dirty mark
  before it refused. Verify says Windows is hibernated, and exits 0 if that is all it finds.
- NTFS that Windows has not let go of, by its journal ([below](#volumes-that-mount-read-only)): the
  same, with the advice to connect the disk to Windows and eject it. When the journal cannot be
  read or is damaged, Repair changes nothing and Verify does not pass the volume; both exit 8.
- APFS: `apfsck` passes over a feature it does not know. linuxfs has it name each
  one in the log as "not checked"; that does not change the result. Its `-u` option
  would instead fail the volume, and did on a `mkapfs` volume that a newer macOS had
  written and whose own `fsck_apfs` found OK ("Cloneinfo id epoch: not supported");
  plain `apfsck` exited 0 there. It cannot check an encrypted volume (it calls the
  keybag of a macOS-made one damaged), so linuxfs refuses those. A volume that macOS
  itself formatted is UNVERIFIED.
- Disk errors: a failed read or write is never "clean" or "repaired"; the exit is 8.
  Upstream's checkers can miss one: `e2fsck -y` writes over a block it could not read
  and exits 1 (fixed); `fsck.f2fs` exits 0 or 1 when a superblock cannot be read, and 1
  when a NAT bits block cannot be written; `btrfs check` exits 0 when a block's other
  copy is good; `ntfsfix -n` exits 0 when its second try can read what the first could
  not. linuxfs patches those four. `apfsck` already stopped at every failed read tried.
  `e2fsck` tries a failed read or write of a block once more at once; if that works,
  it goes on.

Before the checker runs, Disk Utility and `diskutil` unmount the volume, then
mount it again afterwards. They pass the block device (`/dev/diskNsM`);
`fsck_macfuse_<fs>` checks the raw device (`/dev/rdiskNsM`). (Measured on 10.9.5
in CI run 51764827149, job 160034553193, with a stub checker:
`FSLiveVerificationArguments` changed nothing, so linuxfs registers none.)

`fsck_macfuse_<fs>` refuses, with exit 8 and a reason, to check a volume that is
still mounted, a device another program has open (including the whole disk it
is on), or a device that overlaps the startup volume. It also refuses when its
checker is missing or not owned by root alone.

A checker opens the device through the same admission as Erase, minus the wipe: a
partition, or a whole disk with no partitions, whose layout overlaps nothing. It
opens that one device and nothing else, so a volume that names another device is
refused, for Verify too: F2FS or btrfs on several devices, and ext4 with its
journal on another one. It reads no configuration file.

## Spotlight and fsevents

An image you mount with `linuxfs mount IMAGE` is open to root's fseventsd and Spotlight only when macFUSE lets you share
it: you are an admin (in macFUSE's `admin_group`, 80 by default), or its `allow_other` tunable is 1. Then linuxfs passes
macFUSE's `allow_root` option (and only that), so root's processes can reach the volume and Spotlight and fsevents work, as on an HFS+ disk. Non-admin users mount with no Spotlight or fsevents unless the `allow_other` tunable is 1, which lets them use `allow_root` too. That tunable also lets any user mount with `allow_other`, which opens a volume to every local user, as an HFS+ disk with "Ignore ownership" does; linuxfs does that only for a disk mounted for all users (`LINUXFS_ALL_USERS`).

A disk the Mac mounts after login (when it is connected, by `diskutil mount`, or by `linuxfs mount DEVICE`) is mounted
by root, as one mounted before login is: linuxfs's mount daemon, which launchd starts when it is asked, mounts it for
the user at the console. Like an HFS+ disk, it is shared with every user, root's processes included, so Spotlight and
fsevents work on it. Since root mounted it, it stays mounted when you log out, as an HFS+ disk does, still served and
open to whoever logs in next (with `owners`, Linux's ids decide what they can reach). Eject it before logging out if it
should go with you.

Some disks fall back to a mount of your own, which is yours alone, with no Spotlight or fsevents: an encrypted APFS
volume (it needs your password), and any disk while the mount daemon is missing or busy. The Mac runs linuxfs's mount
program for that without your groups, so macFUSE would refuse `allow_root` from it, and linuxfs passes it only when
the `allow_other` tunable is 1.

A plain `umount` of a disk the Mac mounted is refused, since root mounted it: use Finder, `diskutil unmount` or
`linuxfs unmount`.

What root mounts is limited. The daemon mounts only a disk DiskArbitration offers it, of the user at the console (or a
disk image that user attached), never a path to an image file; and the filesystem is always served by the unprivileged
`_linuxfs` user: lklfuse never runs as root.

`linuxfs unmount` unmounts only the volume you name: if another volume has been mounted on top of it, or its folder was moved, it says so and
unmounts nothing. A volume whose disk no longer answers cannot be unmounted, even with `--force`, until macFUSE gives up on it after about two
minutes; `linuxfs unmount` says so within seconds instead of hanging.
`linuxfs unmount --force` unmounts your own mount as `umount -f` does, and any other linuxfs mount (one root made, before login or after)
with `diskutil unmount force`. `linuxfs list`, `linuxfs status` and `linuxfs unmount DEVICE` (a volume's, or a whole disk's, as `diskutil unmountDisk`) show and unmount those too.

## Ownership

A disk's files appear to be yours, as on an external HFS+ disk with "Ignore ownership on this volume" checked, which is
how the Mac mounts every external disk until told otherwise. To see Linux's own owners instead, with the Mac checking
permissions against them, give the volume an `/etc/fstab` line with `owners` (edit it with `sudo vifs`; the type is the
volume's bundle, and the volume is named by `diskutil info`'s Volume UUID, or by `LABEL=` and its name when it has no
UUID, as an NTFS volume has none):

```
UUID=6A698689-F3F0-4B3A-92EF-0C25FD2D3496 none macfuse_ext4 rw,owners
```

It takes effect at the next mount. What you then create on the volume is yours: your Mac user id, and the group of the
folder it is in, as on HFS+ (which also keeps a Linux setgid folder's group). Ids are matched by number only: a Mac user
or group whose id is a Linux user's or group's (the Mac's group 20, `staff`, is `dialout` on many Linux systems) gets
that user's or group's access.

The Mac uses only the first `/etc/fstab` line that names the volume. If the volume is also ignored (`linuxfs ignore`),
add `owners` to linuxfs's line instead of writing a second one, so it reads `rw,noauto,owners # linuxfs`; keep the
`# linuxfs` at its end, by which linuxfs knows the volume is ignored. `linuxfs ignore` and `linuxfs unignore` rewrite
or remove that line, and `owners` with it.

Get Info's "Ignore ownership on this volume" checkbox and `diskutil enableOwnership` do not work on a linuxfs volume,
and Finder reports ownership as not ignored even when it is. These are limits of Mac OS X 10.9 and macFUSE, not
choices: the Mac keeps that setting by a volume ID that only HFS+ stores, it changes a mounted volume in place
(`mount -u`), which macFUSE refuses, and macFUSE has no mount option for the flag Finder reads.

With ownership ignored, changing a file's owner to yourself, or its group to one of yours, does nothing and reports no
error; any other owner is refused ("Operation not permitted"), both as on a Mac disk. Before, every such change reported
success. On the disk, what you create belongs to the owner of the disk's top folder, as a rule Linux's root. So a program
marked setuid or setgid by you would run as root on a Linux machine the disk is taken to, and linuxfs refuses the mark:
`chmod 4755` stores the rest of the mode and says "Permission denied", and `cp -p`, `tar` and `rsync` of such a program
copy it without the mark and report an error (Finder copies it without the mark and says nothing). `sudo`, on a disk the
Mac mounted itself, and a volume with `owners` store the mark. A program that has it already loses it when someone other
than root writes to it, as on Linux and on Mac disks.

## Resource forks and other Mac metadata

What a Mac keeps beside a file's data is kept on a linuxfs volume too, whichever program copies the file:

- **Extended attributes, Finder info and tags** are Linux `user.` attributes, or stay in the form netatalk or Samba gave
  them.
- **Resource forks, and attributes larger than the filesystem takes** (about 4 KB on ext4, 64 KB at most anywhere), go in
  a file named `._NAME` beside NAME, as Mac OS X does it on FAT and exFAT disks. On FAT and exFAT, and for a symbolic link,
  every attribute goes there. Finder and the Mac's own tools move, copy and delete the two together. Windows
  shows the `._` files, and Linux hides them as it does any dot file; there, move them along with NAME. A fork that is
  already an attribute (from `rsync -X`, netatalk or Samba) is read and changed where it is. On Apple File System, a new fork up
  to 64 KB is the file's own, as macOS stores it.
- **Locked** (Finder's Get Info, `chflags uchg`) and **hidden** are kept, and a locked file cannot be changed, moved or deleted
  from the Mac. FAT, exFAT (files only) and Apple File System have a place for a lock that other systems see. Elsewhere it is the attribute
  `user.org.mavergreen.linuxfs.flags`, which Linux ignores, so Linux can still change the file.
- When the disk is too full for a fork or an attribute, the copy fails: `mv` keeps the original, and `mv` and `cp` exit 1.

What a volume cannot keep is refused with an error: access control lists, append-only flags, and a fork beside a file whose name is longer
than 253 bytes (`mv` then keeps the original). FAT and exFAT have no file modes, which `chmod` there does not say, as on Mac
OS X's own FAT and exFAT. Three limits come from Mac OS X's handling of `._` files: a resource fork shorter than
286 bytes reads back padded with zeros to 286 (real ones are longer), one of 1 byte cannot be read, and two hard links to a file do not share its fork.

`tests/lib/mac-metadata.table` lists every operation tested whose result differs from a Mac disk's.

Finder also writes `.DS_Store` files, for a folder's view settings and comments, on linuxfs volumes as on every other disk.

## Volume icon

A linuxfs volume shows the Mac's external-disk icon with a small Tux in its lower-right corner, unless it has a
`.VolumeIcon.icns` of its own. The installer draws that icon on your Mac, from your Mac's own external-disk icon, into
each bundle (`Contents/Resources/linuxfs.icns`). Nothing is written to the volume: the icon is shown as a
`/.VolumeIcon.icns` that `ls -a` does not list and that cannot be changed. Copying or moving your own `.VolumeIcon.icns`
there puts a real one on the volume, which then wins; removing it brings the linuxfs icon back. linuxfs keeps the
volume's Finder Info on the volume, as HFS+ does, so a volume's own icon file shows once that Finder Info has its
custom-icon flag set, as on HFS+, and the flag stays after an eject. If the installer cannot draw the icon, it says so
in `/var/log/install.log`, and the volumes show macFUSE's icon.

Tux was drawn by Larry Ewing (lewing@isc.tamu.edu) with The GIMP and vectorized by Simon Budig; the drawings are
copyrighted by Larry Ewing and Simon Budig. Their notice is in `art/README`, which the pkg installs beside the image.

## Renaming a volume

Rename an ext4, btrfs, XFS, F2FS, NTFS or APFS volume that linuxfs mounted read-write in Finder, as you would any
other. The new name is written into the filesystem as its label, the same one Linux's `e2label`,
`btrfs filesystem label` or `ntfslabel` sets (on APFS, the volume's name), so Linux shows it too and it stays after an
eject. Finder takes the names Disk Utility with MIP takes ("Volume naming and MIP"; XFS: 12 bytes; exFAT, mounted
with the CLI: 11 UTF-16 units and NTFS's characters) and refuses any other: the volume keeps its name, and Finder says
"The name "a,b" can't be used. Try using a name with fewer characters, or with no punctuation marks.", for a name too
long as for a character the filesystem or a mount would not keep (`, : / = \`, a control character, a leading dot; on NTFS
and exFAT also `" * < > ? |`). A script's `set name of disk` gets error -37.

In Terminal, `diskutil rename` takes only 1 to 11 printable uppercase ASCII characters, no spaces, for a linuxfs
volume, with MIP installed or not (`tests/smoke-mavericks.sh` `da_rename_refused` measures "rn lower" refused with MIP): Mavericks'
own rule for third-party filesystems, as for `diskutil eraseVolume`. For any other name, use Finder.

A read-only volume ([which ones](#volumes-that-mount-read-only)) cannot be renamed. A volume `linuxfs ignore` knows by its
name (NTFS, which has no UUID) is no longer ignored once it is renamed: ignore it again.

## Volumes that mount read-only

Whatever `APFSWrite` and `NTFSTakeover` say, linuxfs mounts these read-only:

- APFS: an encrypted volume; a Fusion container; a volume linux-apfs-rw refuses to write: a sealed one (tested with
  the feature bit alone; one macOS sealed is UNVERIFIED), one with dataless snapshots, and one whose volume or container has a read-only-compatible feature, of
  which it knows none. The probe reads those feature bits, so the mount is read-only from the start; if only the driver
  refuses, `linuxfs mount` tries again read-only.
- NTFS: a volume marked dirty, and one with Windows hibernated on it, or shut down with Fast Startup, which keeps a
  session that expects the volume as it was left and need not mark it dirty. Before every read-write NTFS mount,
  `lklfuse -o hibercheck` mounts the volume read-only, on a disk its kernel cannot write, and reads the first page of
  `hiberfil.sys`, judging that file as ntfs-3g does: `hibr` or `HIBR`, or a file shorter than that page, is a session. Unlike
  ntfs-3g, it takes an empty file as none. A file that is there and cannot be read, a check that fails, and one with no
  answer within 30 seconds all mean read-only too. How long the check takes on a very large volume is UNVERIFIED. Shut
  Windows down with Fast Startup off, then connect the disk again. No `-o` option overrides any NTFS case.
- NTFS that Windows has not let go of. `hiberfil.sys` is only on the disk Windows is installed on, so for any disk the probe also
  reads the two restart pages of the volume's journal, `$LogFile`, before anything is written, and takes the newer one, as
  ntfs-3g does. Version 2.0 there means read-only: Windows 8 and later (by ntfs-3g's source) write it while they have the
  volume mounted, so a hibernated Windows or a plain unplug leaves it. Version 1.1 and an empty journal are fine: Windows puts 1.1 back when it
  lets go. Measured on Windows Server 2022 and 2025 (GitHub run 51989011741), on disk images Windows itself formatted: both restart
  pages were 2.0 while a volume was in use, with no dirty mark, and 1.1 after Explorer's Eject, `mountvol /p`, `Dismount-DiskImage` or
  setting the disk offline. UNVERIFIED: a hibernated Windows, a full shutdown, and a real USB stick.
  A journal that cannot be read, or that has a damaged restart page or one of another version, means read-only too. That is stricter than
  ntfs-3g, which makes do with one good page. `mkntfs`, ntfs-3g and ntfs3 leave the journal empty (all `0xff`). So does
  an lklfuse killed while it writes, as measured by `tests/gate0b-linux.sh`; the volume is then read-only for its dirty mark. With
  `-o part=` or `-o type=ntfs3` on an image the probe takes for something else, the journal was not read, so that mount is read-only.

`linuxfs mount` says why. For a volume that mounted by itself, the reason is in `/var/log/system.log`.

An APFS volume on an internal disk does not mount by itself: root's mount daemon refuses to write APFS on a disk that
cannot be ejected, as the root helper does, and does not fall back to read-only. By the same rule `linuxfs mount --ro /dev/diskNsM` mounts it
(UNVERIFIED on an internal disk).

## Preferences

`linuxfs prefs` shows them; `linuxfs prefs KEY on|off` sets one for you. Keys: `ReadOnly` (off by default),
`NTFSTakeover` (on: NTFS on removable disks is linuxfs's) and `APFSWrite` (on: APFS mounts read-write, but for
[these volumes](#volumes-that-mount-read-only)). The mount program runs as root, so it reads your preferences
(`~/Library/Preferences/dev.mavergreen.linuxfs.plist`, when you are at the console) and then the machine's, in
`/Library/Preferences/dev.mavergreen.linuxfs.plist`. Set the machine's with `sudo defaults write
/Library/Preferences/dev.mavergreen.linuxfs KEY -bool true`, for disks mounted before login, when no user's
preferences apply.

## Keeping a volume from mounting by itself

```sh
linuxfs ignore /dev/disk2s1      # or the volume's name, with its disk attached: linuxfs ignore "my data"
linuxfs unignore /dev/disk2s1
linuxfs ignore                   # lists them
```

As for the Mac's own volumes, this is an `/etc/fstab` entry with `noauto` (by the volume's UUID, or its name when it has
none), which the linuxfs helper writes for you: the volume then stays unmounted when its disk is connected, and
`diskutil mount` or Disk Utility's Mount still mounts it. There is no switch for every volume at once. The entry is about
the volume, not the filesystem: an NTFS volume you ignore stays unmounted at connection whether linuxfs or the Mac's own
NTFS would mount it (with `NTFSTakeover` off too), since you asked for that volume not to mount by itself. Installing this
version turns the old `Ignore:NAME` preferences into such entries for the disks attached at the time, and drops the old
`Automount` preference; for each name it could not convert (its disk was not attached), you are told once, at your next
login, to attach it and run `linuxfs ignore`. Uninstalling linuxfs removes its entries, and only those.

## Encrypted APFS

Connecting one shows the Mac's own password dialog (with a checkbox to keep the password in your login keychain). From
a terminal, `printf PASSWORD | linuxfs mount --password-stdin /dev/diskNsM` does it without the dialog.

## Uninstalling

`sudo mavergreen uninstall linuxfs` refuses while a linuxfs volume is mounted, and while a mount is under way (it
waits up to 30 seconds for one to finish first). One thing stays behind: `/var/log/dev.mavergreen.linuxfs.mountd.log`,
the mount daemon's log of what it could not tell syslog (a failure to start). Delete it if you like.

While linuxfs is installed, the disks' lock files in `/var/db/dev.mavergreen.linuxfs.locks` persist across reboots,
harmlessly: a lock ends with the process that held it. The uninstaller removes that directory once it has found no
lock held in it. If the directory is not root's own, mode 0700, the uninstaller says so and leaves it alone.

## Known issues

- **A plain `hdiutil attach` of a disk image sometimes fails with "no mountable file systems", for HFS+ images too.**
  The image is attached and then ejected again before the Mac mounts it, and `diskutil mount` on the disk works. It was
  seen with linuxfs images in an earlier test (5 of 18 plain attaches). In a later test of 100 plain attaches of an
  ext4 image and 100 of an HFS+ one, it happened twice, both times to the HFS+ image (2 of 50 in one loop), and never
  to ext4. The log shows `hdiutil`'s `diskimages-helper` claiming, unmounting and ejecting the disk before any mount,
  on Apple's own HFS+ as on linuxfs: an `hdiutil` problem on 10.9, not linuxfs's. If it happens, attach again.
- **A file with a hole counts its full length in `du`.** macFUSE's kernel extension works out a file's blocks from its
  length and ignores what the file system says. A Mac disk, where a file has no holes, gives the same number. The disk's
  free space is right.
