# APFS Erase

The formatter builds a single-use journal from the pinned apfsprogs constructors.
It uses a bounded 8 MiB block pool. The upstream CLI and filesystem I/O are
excluded. The generator validates the container, checkpoint and volume before
exposing the ordered writes. The writer requires a verified blank slice and
checks identity again before each block and flush. A failed write stops replay.
See [APFS Erase](../../docs/DETAILS.md#apfs-erase) for device and usage limits.

On Mavericks, with the Linux build container available and the pinned toolchain,
SDK and archive accessible as absolute paths under `/Users`, run these commands
from the repository root.

1. `sh build/apfs/test.sh "$CLANG_BIN" "$SDK" "$APFS_ARCHIVE"`
2. `sh tests/media-test.sh && sh tests/media-formatter-test.sh`
3. `sh tests/formatters-test.sh`
4. `sh tests/package-test.sh`

The tests exercise fake admission, in-memory failures and private regular files.
They never invoke the installed formatter on a disk. The Linux image tests use
`blkid` and `apfsck`. Live Erase qualification requires an isolated disposable VM.
