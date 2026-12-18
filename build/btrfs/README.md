# Btrfs formatter candidate

This directory is part of the local Erase qualification branch. The package on this branch
advertises the candidate when staging a full formatter set. Do not distribute it or run
the device binary on a host Mac.

The generator adapts the pinned btrfs-progs source in a temporary build directory.
The private tree uses the read end of a pipe for descriptor bookkeeping. Reads see the
most recent overlapping writes in a bounded in-memory log. Generation must finish and
close its duplicate before the caller can replay any operations. The generator accepts
one invocation per process. The dry test binary exports to a pipe only.

For a nonblank input, source.c checks both superblocks, both copies of the chunk and
root leaves, and the paired top-level nodes for extent, device, filesystem and checksum
trees. device-extents.h requires a one-to-one match with the chunk stripes. Erase
requires an exclusive held descriptor in addition to these checks. All reads used for
recognition match the initial SHA-256 scan. Only fixed, sequential slice-relative
addresses are used for clearing. Never pass untrusted metadata offsets to a write.
This single-process formatter is serialized and its static buffers are non-reentrant.

Run these checks from the repository root. The first command runs on Mavericks with the
Linux build container available and three absolute paths visible under /Users.
The other commands use the usual project test prerequisites.

1. `sh build/btrfs/test.sh "$CLANG_BIN" "$SDK" "$BTRFS_ARCHIVE"`
2. `sh tests/media-test.sh`
3. `sh tests/formatters-test.sh`
4. `sh tests/package-test.sh`

These tests exercise generated images, injected faults, simulated I/O and package fixtures.
They cannot qualify a real device, the DiskManagement handoff, or the GUI.
