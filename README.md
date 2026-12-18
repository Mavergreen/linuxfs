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

Formatting requires directly attached AHCI storage with GPT. **APFS creation
requires an all-zero partition** and creates one unencrypted volume.
It leaves APFS mounts read-only by default. Btrfs accepts a blank partition or
a supported single-device Btrfs volume. Formatting as NTFS leaves the choice of
mount driver unchanged. See [Erase formatters](docs/DETAILS.md#erase-formatters)
for the exact limits and tested configurations.

1. Check the disk and its size. To replace a volume, select the indented partition
   under its disk. Use whole-disk Erase only on a blank disk.
2. Choose **Erase** and select the format marked **(linuxfs)**. Use a short ASCII
   name such as `ARCHIVE`.
3. Check the target in the confirmation dialog. Cancel if it names the entire
   disk when you intended to erase a partition.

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
