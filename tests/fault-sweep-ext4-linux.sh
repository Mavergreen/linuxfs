#!/bin/sh
# platform: host-agnostic -- E3 mounted ext4 and native Linux readback
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
exec python3 -B "$ROOT/tests/lib/fault-sweep-ext4.py"
