# APFS Erase

The formatter builds a single-use journal from the pinned apfsprogs constructors
using a bounded 65,536-block pool (4 KiB blocks). The upstream CLI and filesystem
I/O are excluded. `generator.c` validates the container, checkpoint and volume
before exposing the ordered writes. `writer.c` accepts 512–4096-byte power-of-2
sectors, wipes targeted stale superblock regions via `tools/wipe.c`
(`media_wipe_signatures`), replays the journal with barriers while `newfs.c`
rechecks live media binding via `tools/media-darwin.c`, and verifies only the
emitted metadata blocks. A failed write stops replay. See
[APFS Erase](../../docs/DETAILS.md#apfs-erase) for device and usage limits.

On Mavericks, with the Linux build container available and the pinned toolchain,
SDK and archive accessible as absolute paths under `/Users`, run these commands
from the repository root.

1. `sh build/apfs/test.sh "$CLANG_BIN" "$SDK" "$APFS_ARCHIVE"`
2. `sh tests/media-test.sh && sh tests/media-formatter-test.sh && sh tests/wipe-test.sh`
3. `sh tests/formatters-test.sh`
4. `sh tests/package-test.sh`

The tests exercise fake admission, in-memory failures, stale-signature wiping,
and private regular files. They never invoke the installed formatter on a disk.
The Linux image tests use `blkid` and `apfsck`. Live Erase qualification runs in
a disposable Mavericks VM (`tests/erase-mavericks.sh`).
