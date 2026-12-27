#!/bin/sh
# usage: build-racefs.sh -- tests/deadlock/racefs, for 10.9 x86_64, against the installed macFUSE's libfuse 2
set -eu
cd "$(dirname "$0")"
/usr/local/mavergreen/clang22/bin/clang --no-default-config --target=x86_64-apple-macos10.9 -isysroot /usr/local/mavergreen/sdk10-9/SDKs/MacOSX10.9.sdk \
  -O2 -Wall -Wextra -Wno-unused-parameter -D_FILE_OFFSET_BITS=64 -I/usr/local/include/fuse racefs.c -fuse-ld=lld /usr/local/lib/libfuse.2.dylib -o racefs
