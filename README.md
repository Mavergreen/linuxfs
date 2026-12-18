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

### Erase as ext4, NTFS, F2FS or Btrfs

**Back up the entire disk first.** Erase destroys data. Disk Utility can replace the
partition map and clear data before the formatter checks the target. A refusal
cannot undo those changes.

In Disk Utility’s Erase format list, choose **Linux ext4 (linuxfs)**, **Windows NTFS (linuxfs)**,
**Linux F2FS (linuxfs)** or **Linux btrfs (linuxfs)**. Use a short uppercase ASCII name
such as `ARCHIVE`. Formatting as NTFS does not change which driver mounts NTFS volumes.

**Use whole-disk Btrfs Erase only on blank media.** To replace a supported
single-device Btrfs volume, select the indented partition under its disk and verify
the partition in the confirmation dialog. Btrfs requires direct AHCI attachment,
GPT and 512-byte logical and physical sectors. See [Btrfs Erase](docs/DETAILS.md#btrfs-erase)
for size limits, supported layouts and command-line instructions.

### Encrypted APFS

Connecting one shows the Mac's own password dialog.

### APFS write support

Read-only by default.
[Write support is experimental](https://github.com/linux-apfs/linux-apfs-rw).
To read-write mount external disks:

```sh
linuxfs prefs APFSWrite on
```

### NTFS write support

Uses the Mac's read-only built-in NTFS by default.
To read-write mount external disks:

```sh
linuxfs prefs NTFSTakeover on
```

### Uninstalling

```sh
sudo mavergreen uninstall linuxfs
```

### More

How disks are mounted, ownership, the volume icon, preferences and known issues: [docs/DETAILS.md](docs/DETAILS.md).
