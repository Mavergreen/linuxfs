#!/usr/bin/env python3
"""Make the first Linux E6 fixture. Run inside the Linux build container."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


STAMP = 1700000000
FEATURE = "ext4-metadata-csum-seed"
CONTENTS = {
    "payload/letter.txt": b"A maker-side file, kept byte for byte.\n",
    "payload/binary.bin": bytes(range(256)) * 64,
}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: e6-linux-maker.py OUTPUT_DIR")
    out = Path(sys.argv[1]).resolve()
    recipe = digest(Path(__file__).read_bytes())
    artifact = out / (FEATURE + "-" + recipe)
    entries = {}
    for name, data in sorted(CONTENTS.items()):
        entries[name] = {
            "size": len(data), "sha256": digest(data),
            "mtime_ns": STAMP * 1000000000,
            "xattrs": {"user.e6_maker": b"linux".hex()},
        }
    manifest = {"version": 1, "maker": "linux", "variant": FEATURE,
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
        for name, data in sorted(CONTENTS.items()):
            path = source / name
            path.write_bytes(data)
            os.utime(path, (STAMP, STAMP))
            os.setxattr(path, "user.e6_maker", b"linux")
        image = tmp / "disk.img"
        with image.open("wb") as f:
            f.truncate(64 * 1024 * 1024)
        subprocess.run(["mkfs.ext4", "-q", "-F", "-O", "metadata_csum_seed",
                        "-d", str(source), str(image)], check=True)
        (tmp / "manifest.json").write_text(json.dumps(manifest, sort_keys=True, indent=2) + "\n")
        tmp.rename(artifact)
    print(artifact)


if __name__ == "__main__":
    main()
