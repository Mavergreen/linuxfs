#!/usr/bin/env python3
"""Compare a mounted E6 volume with its separately supplied maker manifest."""
import hashlib
import json
import os
from pathlib import Path
import stat
import sys


def check(mount, manifest_path):
    manifest = json.loads(Path(manifest_path).read_text())
    if manifest.get("version") != 1 or manifest.get("maker") != "linux":
        raise ValueError("invalid E6 manifest")
    expected = manifest["entries"]
    if not isinstance(expected, dict) or not expected:
        raise ValueError("empty E6 manifest")
    found = {}
    found_dirs = set()
    for base, dirs, files in os.walk(mount, followlinks=False):
        if base == str(mount) and "lost+found" in dirs:
            if any((mount / "lost+found").iterdir()):
                raise ValueError("lost+found is not empty")
        dirs[:] = [d for d in dirs if not (base == str(mount) and d == "lost+found")]
        for name in dirs + files:
            path = Path(base) / name
            rel = path.relative_to(mount).as_posix()
            mode = path.lstat().st_mode
            if stat.S_ISREG(mode):
                found[rel] = path
            elif stat.S_ISDIR(mode):
                found_dirs.add(rel)
            else:
                raise ValueError("unexpected non-file: " + rel)
    if found_dirs != set(manifest["directories"]):
        raise ValueError("directory set differs: missing=%s extra=%s" %
                         (sorted(set(manifest["directories"]) - found_dirs),
                          sorted(found_dirs - set(manifest["directories"]))))
    if set(found) != set(expected):
        raise ValueError("file set differs: missing=%s extra=%s" %
                         (sorted(set(expected) - set(found)), sorted(set(found) - set(expected))))
    for rel, wanted in expected.items():
        if rel.startswith("/") or ".." in Path(rel).parts:
            raise ValueError("unsafe manifest path: " + rel)
        path = found[rel]
        actual = path.read_bytes()
        if len(actual) != wanted["size"] or hashlib.sha256(actual).hexdigest() != wanted["sha256"]:
            raise ValueError("content differs: " + rel)
        if path.stat().st_mtime_ns != wanted["mtime_ns"]:
            raise ValueError("mtime differs: " + rel)
        xattrs = {name: os.getxattr(path, name).hex() for name in os.listxattr(path)}
        if xattrs != wanted["xattrs"]:
            raise ValueError("xattrs differ: " + rel)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("usage: e6-native-readback.py MOUNT MANIFEST")
    try:
        check(Path(sys.argv[1]).resolve(), sys.argv[2])
    except (OSError, ValueError, KeyError, TypeError) as e:
        raise SystemExit("E6 native readback: " + str(e))
    print("E6 native readback: manifest matches mounted files, times, and xattrs")
