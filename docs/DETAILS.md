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

Every linuxfs volume, however it is mounted, reads in 64 KiB blocks (macFUSE's `blocksize=65536`; macFUSE's own default
is 4 KiB), so the Mac fetches a large file in a sixteenth of the requests, and a file's preferred I/O size (`stat -f %k`)
is 65536. A volume's capacity and free space (`df`, Finder) are the filesystem's own, as before. An image mounted with
`linuxfs mount IMAGE -o blocksize=N` uses N instead.

## Erase formatters

**Back up the entire disk before using Erase.** A failed format can leave a
partially written filesystem. Disk Utility may also repartition the disk or
clear data before linuxfs gets control. Erase provides no secure deletion guarantee.

| Disk Utility format | GPT partition type | Advertised partition size |
| --- | --- | --- |
| Linux ext4 (linuxfs) | Linux Filesystem Data | 16 MiB to 16 TiB |
| Windows NTFS (linuxfs) | Microsoft Basic Data | 16 MiB to 16 TiB |
| Linux F2FS (linuxfs) | Linux Filesystem Data | 128 MiB to 64 GiB |
| Linux btrfs (linuxfs) | Linux Filesystem Data | 268,394,496 bytes to 64 GiB |
| APFS (linuxfs) | Apple APFS | 268,394,496 bytes to 64 GiB |

The table gives the limits registered with Mavericks. Individual formatters may
reject a device within those limits. Use 1–11 printable ASCII characters for the
name, excluding slash and colon. Mavericks can impose additional restrictions.
XFS remains mount-only. Erase adds no Verify or Repair support.

The writers admit directly attached AHCI GPT partitions. The formatter adapters
accept a single raw partition identifier. The native tools check the live media
identity, mount table, neighboring partitions and both GPT metadata areas before
writing. They hold an exclusive descriptor during formatting. The lock allows
some reads of the containing disk. The mount daemon uses its own policy.

If Erase reports “Resource busy”, stop and inspect the disk and its partitions.
The formatter may have been unable to verify the target or obtain exclusive
access. Never force the operation. Disk Utility may already have changed GPT.

### ext4, NTFS and F2FS

To replace a volume, select its partition under the disk and verify the name in
the confirmation dialog. For the command line, the format identifiers are
`ext4`, `NTFS-linuxfs` and `F2FS`. The NTFS adapter uses the block device and
preserves the existing mount policy. F2FS uses one device with discard disabled.

Mavericks VM qualification covered blank disks and replacement of a volume
with the same filesystem on clean installs and upgrades. Tests used 256 MiB
virtual SATA disks. They checked new volume identifiers, replacement of the
previous directory contents, and writing and reading a file across remounts of
an exported image. They did not cover every filesystem conversion or physical
disk Erase.

### APFS Erase

Use **APFS (linuxfs)** only on blank media. The formatter requires an all-zero
partition, 512-byte logical and physical sectors and a size divisible by 4096.
It creates one container with one unencrypted volume. It cannot erase a volume
inside an existing container, resize a container, or create encrypted or Fusion
volumes. An existing APFS container can hold multiple volumes and snapshots.
Do not use whole-disk Erase as a workaround for a refusal.

The formatter constructs the metadata in memory and scans the entire target
before writing. It flushes the metadata before writing the primary container
superblock, flushes again and checks the entire partition against the generated
image. Full scans can take time. Creating a volume leaves `APFSWrite` unchanged.
The default mount is read-only.

[APFS qualification on Mavericks](https://github.com/Mavergreen/linuxfs/actions/runs/50316167540)
covered clean installs and upgrades on blank 256 MiB virtual SATA disks through
Disk Utility and `diskutil`. Linux checked the exported images with `apfsck`.
The nonblank tests invoked the formatter directly and verified unchanged bytes
after refusal. They give no guarantee that Disk Utility preserves data before
calling the formatter. We did not test Erase on physical disks.

### Btrfs Erase

**Back up the whole disk before choosing Erase.** Only use whole-disk Erase on
blank media. In a [Mavericks VM test](https://github.com/Mavergreen/linuxfs/actions/runs/50294953123),
`diskutil eraseDisk` cleared the primary superblock before calling the formatter.
The formatter refuses a surviving backup on its own. Treat any failed Erase as
potentially destructive and stop before attempting recovery.

To replace a supported Btrfs volume without repartitioning the disk, identify
the partition with `diskutil list` and verify its parent and size with
`diskutil info`. Inspect the files separately, verify your backup and quit
applications using the volume. Both methods destroy all files on the partition.

- In Disk Utility, select the indented partition under the correct disk. It may
  appear as a device identifier such as `disk1s1`. Choose **Erase** and **Linux
  btrfs (linuxfs)**. Enter a short label. Confirm only if the dialog names the
  intended partition. Cancel if it asks to erase the disk.
- In Terminal, use `diskutil eraseVolume btrfs ARCHIVE /dev/diskNsM`, substituting
  your desired label and the **partition** identifier you verified.

Btrfs requests Linux Filesystem Data. The raw slice needs 512-byte logical
and physical sectors, a unique firmware identity, and a size divisible by 4096 bytes
from 268,394,496 bytes through 64 GiB. It accepts an all-zero slice or a restricted
single-device Btrfs layout. Existing Btrfs requires matching CRC32C superblocks, a
single-leaf chunk tree with local data and duplicated metadata, consistent device extents,
and matching root blocks. These checks can reject healthy volumes with other layouts.
They do not check every file. Other source filesystems are unsupported.
Qualification covered 256 MiB virtual SATA disks on Mavericks, including
[clean installs and upgrades](https://github.com/Mavergreen/linuxfs/actions/runs/50296816682)
plus partition replacement in [Disk Utility](https://github.com/Mavergreen/linuxfs/actions/runs/50301464589)
and [both successful eraseVolume jobs](https://github.com/Mavergreen/linuxfs/actions/runs/50298616365).
Larger sizes were tested with generated images. We did not test Erase on physical disks.

The formatter generates the filesystem in memory before changing the slice. It hashes
the current contents, verifies source metadata and rechecks each affected chunk before
clearing it. It then verifies blankness, replays the ordered writes and flushes on the
held descriptor, and compares the entire slice with the generated image. Full scans
can take time. This operation provides no secure deletion guarantee. Failure after writing
begins can leave a partial filesystem.

### Formatter sources

The version files under `components/` pin the sources and checksums for e2fsprogs,
ntfs-3g, f2fs-tools, btrfs-progs and apfsprogs. `build/build-formatters.sh` builds
the formatters. Each filesystem bundle includes its upstream license and notices.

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

`linuxfs unmount --force` unmounts your own mount with `umount -f`, and any other linuxfs mount (one root made, before login or after)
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

## Preferences

`linuxfs prefs` shows them; `linuxfs prefs KEY on|off` sets one for you. Keys: `ReadOnly`, `NTFSTakeover` and
`APFSWrite`. The mount program runs as root, so it reads your preferences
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
- **Resource forks on Linux volumes cannot be read through macFUSE.** A resource fork stored by netatalk or Samba, or
  brought from a Mac by `rsync -X`, stays on the disk, but the Mac cannot read or write it through linuxfs: macFUSE's
  library refuses every request for `com.apple.ResourceFork` from a file system that, like linuxfs, does not use
  macFUSE's Mac extensions. linuxfs does not list the attribute, so `xattr -l` and `rsync -aX` from the volume work, and
  copies to a Mac disk arrive without the fork.
