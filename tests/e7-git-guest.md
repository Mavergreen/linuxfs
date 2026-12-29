# E7 Git guest evidence (hand scenario)

Run `sh tests/e7-git-guest.sh LINUX-MADE-FS-TEST OUT` only in a disposable,
nonroot Mac OS X 10.9 guest with the installed linuxfs product and a runnable
Git. `LINUXFS_DISPOSABLE_GUEST=1` admits the run. Whether Git is available in
the current guest is **UNVERIFIED**. The script fails visibly if it is absent.

The fixed set is ext4, NTFS, Btrfs, XFS, F2FS and APFS. For each, the script
copies one Linux-made image, attaches it as a device, asks the installed
product to mount that device through DiskArbitration, and requires the exact
`/dev/diskN on MOUNT (macfuse_FS, ...)` record before calling
`e7-git-darwin.sh`. The HFS+ control lives on the guest's root volume under
`/private/tmp`. It unmounts and detaches without force before archiving the
post-write image. A failed cleanup retains the raw image and logs in the
printed `/private/tmp/e7-git-guest.*` directory. The runner binds the
attached device to that exact image with `hdiutil info` before use and
requires the image to disappear from `hdiutil info` after detach. If it
cannot identify or detach an attached image, the run is red and the printed
scratch directory needs manual inspection before the guest is reused.

`OUT/FS/` contains the compressed detached image and its SHA-256, the source
and post-write raw-image SHA-256s, `control.result`, `target.result`, the
target repository's path within the image, and attach/mount/scenario/unmount/
detach logs. `OUT/complete` is written only after all six guest rows pass.
The compressed image is decompressed and compared with the detached raw
image's SHA-256 before a row passes.
The later Linux readback must independently verify every archived image and
repository, including the target path, Git objects and working bytes.

An isolated manual workflow (`.github/workflows/e7-git-guest.yml`, triggered
only by `workflow_dispatch`) stages this end-to-end without altering
`release.yml`, `on-mavericks.yml`, or push gates: it builds the current
commit's `linuxfs` `.pkg` and the six Linux-made source images, probes whether
`git` runs (`git --version` and `git init`) in the disposable 10.9 guest
before installing packages (failing loudly with retained probe output if not),
runs `tests/e7-git-guest.sh`, uploads the probe and evidence bundles as
artifacts, and follows with a Linux readback job (`tests/lib/check-fs.sh` and
`tests/lib/e7-git-readback-linux.sh` using native Linux kernel drivers for
ext4, NTFS, Btrfs, XFS and F2FS, and Linux `lklfuse` as an explicitly labeled
fallback for APFS).

No guest run, detached-image Linux readback or CI gate result is claimed here;
all guest and CI outcomes remain **UNVERIFIED** until dispatched and measured.
