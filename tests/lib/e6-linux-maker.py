#!/usr/bin/env python3
"""Make recipe-hashed Linux E6 fixtures. Run inside the Linux build container."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


STAMP = 1700000000
CONTENTS = {
    "payload/letter.txt": b"A maker-side file, kept byte for byte.\n",
    "payload/binary.bin": bytes(range(256)) * 64,
}
VARIANTS = {
    "metadata_csum_seed": ("ext4-metadata-csum-seed", "metadata_csum_seed", CONTENTS, (), 64),
    "inline_data": ("ext4-inline-data", "inline_data", {"payload/tiny.txt": b"tiny-inline-file"}, (), 64),
    "bigalloc": ("ext4-bigalloc-16k", "bigalloc", {"payload/probe.txt": b"bigalloc-probe"},
                 ("-C", "16384"), 128),
    "ext3_journal": ("ext3-journal", "has_journal", CONTENTS, (), 128),
    "ext2_basic": ("ext2-basic", "no-journal", CONTENTS, (), 128),
}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--variant", choices=sorted(VARIANTS), default="metadata_csum_seed")
    parser.add_argument("output_dir")
    args = parser.parse_args()
    out = Path(args.output_dir).resolve()
    feature, mkfs_feature, contents, mkfs_extra, size_mib = VARIANTS[args.variant]
    recipe = digest(Path(__file__).read_bytes() + args.variant.encode("ascii"))
    artifact = out / (feature + "-" + recipe)
    entries = {}
    for name, data in sorted(contents.items()):
        entries[name] = {
            "size": len(data), "sha256": digest(data),
            "mtime_ns": STAMP * 1000000000,
            "xattrs": {"user.e6_maker": b"linux".hex()},
        }
    manifest = {"version": 1, "maker": "linux", "variant": feature,
                "recipe_sha256": recipe, "directories": ["payload"], "entries": entries}
    if artifact.exists():
        if not (artifact / "disk.img").is_file() or not (artifact / "manifest.json").is_file():
            raise RuntimeError("incomplete cached artifact: " + str(artifact))
        if json.loads((artifact / "manifest.json").read_text()) != manifest:
            raise RuntimeError("cached manifest differs from current recipe: " + str(artifact))
        print(artifact)
        return
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".e6-maker-", dir=out) as tmp:
        tmp = Path(tmp)
        source = tmp / "source"
        (source / "payload").mkdir(parents=True)
        for name, data in sorted(contents.items()):
            path = source / name
            path.write_bytes(data)
            os.utime(path, (STAMP, STAMP))
            os.setxattr(path, "user.e6_maker", b"linux")
        image = tmp / "disk.img"
        with image.open("wb") as f:
            f.truncate(size_mib * 1024 * 1024)
        if args.variant in ("ext3_journal", "ext2_basic"):
            mkfs = "mkfs.ext3" if args.variant == "ext3_journal" else "mkfs.ext2"
            command = [mkfs, "-q", "-F", "-d", str(source), str(image)]
        else:
            command = ["mkfs.ext4", "-q", "-F", "-O", mkfs_feature,
                       *mkfs_extra, "-d", str(source), str(image)]
        subprocess.run(command, check=True)
        (tmp / "manifest.json").write_text(json.dumps(manifest, sort_keys=True, indent=2) + "\n")
        tmp.rename(artifact)
    print(artifact)


if __name__ == "__main__":
    main()
