# Linux Filesystems for Mavericks

Mount many kinds of filesystems on Mac OS X 10.9 Mavericks.

Inspired by
[anylinuxfs](https://github.com/nohajc/anylinuxfs),
but instead of a VM it's implemented in native processes via
[LKL](https://github.com/lkl/linux)
and FUSE.

## Usage

1. Install [macFUSE for Mavericks](https://github.com/Mavergreen/macfuse/releases/latest)
2. Install this
3. Connect any supported filesystem, use normally, eject normally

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

### Erase as ext4, NTFS, F2FS, Btrfs or APFS

**Back up the entire disk first.** Erase destroys data. Disk Utility can replace the
partition map and clear data before the formatter checks the target. A refusal
cannot undo those changes.

Erase works on non-system drives (USB, Thunderbolt, FireWire, SD, SATA, NVMe, and
disk images) with 512-byte or 4K sectors, and reformats non-blank partitions directly:

- `ext4`, `NTFS`, `F2FS`, and `Btrfs` support GPT, MBR, Apple Partition Map (APM),
  and partitionless whole disks.
- `APFS` requires GPT and creates one unencrypted volume.
- The startup disk, mounted volumes (including FileVault 2 / CoreStorage and
  AppleRAID backing partitions), and overlapping siblings are refused; separate
  unmounted data partitions on the same disk as the startup volume are allowed.
- Formatting leaves `APFSWrite` and `NTFSTakeover` unchanged (both on by default,
  so a new APFS volume, or NTFS on a removable disk, mounts read-write). XFS remains mount-only.

Install [MIP](https://mavericksforever.com) (`mavericksforever.com`) so Disk Utility
accepts filesystem-native volume names (lowercase, spaces, UTF-8, and each
filesystem's real length limit). Without MIP, Mavericks' built-in Disk Utility
restricts third-party names to 1–11 uppercase ASCII characters without spaces, and
`diskutil` on the command line enforces the same built-in check. See
[Erase formatters](docs/DETAILS.md#erase-formatters) for exact limits and details.

1. Check the disk and its size. To replace a volume, select the indented partition
   under its disk. Use whole-disk Erase only when you mean to replace the entire disk.
2. Choose **Erase** and select the format marked **(linuxfs)**. Enter a volume name
   (or a short uppercase ASCII name such as `ARCHIVE` if MIP is not installed).
3. Check the target in the confirmation dialog. Cancel if it names the entire
   disk when you intended to erase a partition.

### Renaming a volume

Rename a volume in Finder, as you would any other. In Terminal, `diskutil rename` takes only 1–11 uppercase ASCII
characters, without spaces, for a linuxfs volume: Mavericks' own rule for third-party filesystems.
[More on renaming](docs/DETAILS.md#renaming-a-volume).

### Encrypted APFS

Connecting one shows the Mac's own password dialog.

### APFS write support

Read-write by default (never an encrypted or Fusion volume).
[Write support is experimental](https://github.com/linux-apfs/linux-apfs-rw).
To mount APFS read-only:

```sh
linuxfs prefs APFSWrite off
```

### NTFS write support

linuxfs mounts NTFS on removable disks read-write by default; internal disks
keep the Mac's read-only built-in NTFS. To leave removable disks to it too:

```sh
linuxfs prefs NTFSTakeover off
```

### Uninstalling

```sh
sudo mavergreen uninstall linuxfs
```

### More

How disks are mounted, ownership, the volume icon, preferences and known issues: [docs/DETAILS.md](docs/DETAILS.md).
