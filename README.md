# Linux Filesystems for Mavericks

Mount many kinds of filesystems on Mac OS X 10.9 Mavericks.

Inspired by
[anylinuxfs](https://github.com/nohajc/anylinuxfs),
but instead of a VM it's implemented in native processes via
[LKL](https://github.com/lkl/linux)
and FUSE.

## Usage

1. Install [macFUSE for Mavericks](https://github.com/Mavergreen/macfuse/releases/latest)
2. Install [MIP](https://mavericksforever.com) (linuxfs's installer refuses without it)
3. Install this
4. Connect any supported filesystem, use normally, eject normally

General CLI options:

```sh
linuxfs help
```

### Supported filesystems

- APFS
- NTFS
- ext4 (and 3 and 2)
- btrfs
- xfs
- f2fs

### Erase as ext4, NTFS, F2FS, XFS, Btrfs or APFS

**Back up the entire disk first.** Erase destroys data. Disk Utility can replace the
partition map and clear data before the formatter checks the target. A refusal
cannot undo those changes.

Erase works on non-system drives (USB, Thunderbolt, FireWire, SD, SATA, NVMe, and
disk images) with 512-byte or 4K sectors, and reformats non-blank partitions directly:

- `ext4`, `NTFS`, `F2FS`, `XFS` and `Btrfs` support GPT, MBR, Apple Partition Map (APM),
  and partitionless whole disks.
- `APFS` requires GPT and creates one unencrypted volume.
- The startup disk, mounted volumes (including FileVault 2 / CoreStorage and
  AppleRAID backing partitions), and overlapping siblings are refused; separate
  unmounted data partitions on the same disk as the startup volume are allowed.
- Formatting leaves `APFSWrite` and `NTFSTakeover` unchanged (both on by default,
  so a new APFS or NTFS volume on a removable disk mounts read-write).

With MIP, Disk Utility takes filesystem-native volume names (lowercase, spaces, UTF-8,
and each filesystem's real length limit). `diskutil` on the command line keeps
Mavericks' own rule: 1–11 uppercase ASCII characters without spaces. See
[Erase formatters](docs/DETAILS.md#erase-formatters) for exact limits and details.

1. Check the disk and its size. To replace a volume, select the indented partition
   under its disk. Use whole-disk Erase only when you mean to replace the entire disk.
2. Choose **Erase** and select the format marked **(linuxfs)**. Enter a volume name.
3. Check the target in the confirmation dialog. Cancel if it names the entire
   disk when you intended to erase a partition.

### First Aid

Disk Utility's **First Aid** verifies ext4, F2FS, btrfs and unencrypted APFS
volumes, and repairs ext4 and F2FS. On NTFS it checks and fixes only the basics;
Windows' `chkdsk` does the rest. On btrfs and APFS, Repair only checks again;
to repair damage there, use Linux or a newer macOS. [More on First Aid](docs/DETAILS.md#first-aid).

### Renaming a volume

Rename a volume in Finder, as you would any other. In Terminal, `diskutil rename` takes only 1–11 uppercase ASCII
characters, without spaces, for a linuxfs volume, even with MIP: Mavericks' own rule for third-party filesystems.
[More on renaming](docs/DETAILS.md#renaming-a-volume).

### Encrypted APFS

Connecting one shows the Mac's own password dialog.

### APFS write support

Read-write by default, except encrypted, Fusion and sealed volumes and
[a few others](docs/DETAILS.md#volumes-that-mount-read-only). An APFS volume on an internal disk
does not mount by itself.
[Write support is experimental](https://github.com/linux-apfs/linux-apfs-rw).
To mount APFS read-only:

```sh
linuxfs prefs APFSWrite off
```

### NTFS write support

linuxfs mounts NTFS on removable disks read-write by default; internal disks
keep the Mac's read-only built-in NTFS. A volume Windows did not shut down cleanly
mounts read-only, and so does the disk Windows itself is installed on while Windows
is hibernated (Fast Startup does this too): shut Windows down with Fast Startup off
first. linuxfs cannot tell that a data disk was unplugged from a hibernated Windows,
so eject data disks in Windows before you unplug them. To leave removable disks to
the Mac's built-in NTFS too:

```sh
linuxfs prefs NTFSTakeover off
```

### Uninstalling

```sh
sudo mavergreen uninstall linuxfs
```

If you uninstalled linuxfs in the past, installed it again, and it now ignores saved disk passwords, run this once as
yourself, without `sudo`:

```sh
launchctl load -w /Library/LaunchAgents/dev.mavergreen.linuxfs.agent.plist
```

### More

How disks are mounted, ownership, the volume icon, preferences and known issues: [docs/DETAILS.md](docs/DETAILS.md).
