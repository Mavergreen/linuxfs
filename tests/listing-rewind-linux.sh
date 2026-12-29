#!/bin/sh
# platform: host-agnostic -- a focused ext4 Linux FUSE check for the two readdir mutants; the full listing-linux.sh covers all eight
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LISTING_ONLY=rewind
export LISTING_ONLY
exec sh "$ROOT/tests/listing-linux.sh" ext4
