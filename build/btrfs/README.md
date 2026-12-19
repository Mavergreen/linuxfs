# Btrfs Erase formatter

See [Erase formatters](../../docs/DETAILS.md#erase-formatters) for supported devices and limits.

`format.c` adapts the pinned btrfs-progs source (`shadow/`) in a temporary build
directory. The private tree uses the read end of a pipe for descriptor bookkeeping,
resolving all reads and writes against a bounded in-memory operation log (up to
65,536 operations). Generation must finish and close its duplicate before the caller
can replay any operations, and accepts one invocation per process.

`writer.c` accepts 512–4096-byte power-of-2 sectors on any admitted partition or
partitionless whole disk (`tools/media-darwin.c`), wipes targeted stale superblock
regions via `tools/wipe.c` (`media_wipe_signatures`), replays the ordered writes
and flushes while `newfs.c` rechecks live media binding, and verifies only the
emitted metadata ranges without scanning the full slice.

Run these checks from the repository root. The first command runs on Mavericks with the
Linux build container available and three absolute paths visible under `/Users`.
The other commands use the usual project test prerequisites.

1. `sh build/btrfs/test.sh "$CLANG_BIN" "$SDK" "$BTRFS_ARCHIVE"`
2. `sh tests/media-test.sh && sh tests/media-formatter-test.sh && sh tests/wipe-test.sh`
3. `sh tests/formatters-test.sh`
4. `sh tests/package-test.sh`

These tests exercise generated images, injected faults, simulated I/O, stale-signature
wiping, and package fixtures. Live Erase qualification runs in a disposable Mavericks VM
(`tests/erase-mavericks.sh`).
