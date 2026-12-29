#!/bin/sh
# platform: macOS-only -- hdiutil says which images are attached
#   usage: drop-work.sh DIR [NAME]    removes a passed test's directory, or only NAME in it, unless an image there is still attached (then it says so, exit 1)
# platform: deleting the file under an attached image panicked a 10.9 Mac
set -u
{ [ "$#" -eq 1 ] || [ "$#" -eq 2 ]; } && [ -n "$1" ] || { echo "usage: drop-work.sh DIR [NAME]" >&2; exit 2; }
[ -d "$1" ] || exit 0
d=$(cd "$1" && pwd -P) && at=$(hdiutil info) || exit 1
if printf '%s\n' "$at" | grep '^image-path' | grep -qF "$d/"; then echo "drop-work.sh: $d kept: an image in it is still attached" >&2; exit 1; fi
if [ "$#" -eq 2 ]; then rm -f "${d:?}/$2"; else rm -rf "${d:?}"; fi
