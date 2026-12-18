#!/usr/bin/python
"""Dry lock on the first 256 MiB GPT leaf only."""
import re
import subprocess
import sys

ahci = __import__('btrfs-ahci')


def main():
    ahci.scratch.probe.require_guest()
    with open('scout-bin/ahci.sha256') as stream:
        digest = stream.read()
    if not re.match(r'^[0-9a-f]{64}\Z', digest):
        sys.exit('invalid host baseline')
    names, ids = ahci.attest(large=True)
    # Vary one expected ID at a time. Neither stale receipt can reach O_RDWR.
    controls = ((ids[2], ids[1], 6), (ids[0], ids[2], 3), (ids[0], ids[1], 0))
    for parent, leaf, expected in controls:
        if ahci.attest(large=True) != (names, ids):
            sys.exit('fixture changed before dry admission')
        child = subprocess.Popen(['./scout-bin/btrfs-dry', names[0], '1',
                                  parent, leaf, ids[2], digest, ids[0], ids[1]], stdout=subprocess.PIPE)
        output = child.communicate()[0]
        sys.stdout.write(output)
        sys.stdout.flush()
        attempts = [line for line in output.splitlines() if line.startswith('exclusive open attempt ')]
        wanted = [] if expected in (3, 6) else ['exclusive open attempt /dev/r' + names[1]]
        if child.returncode != expected or attempts != wanted or ahci.attest(large=True) != (names, ids):
            sys.exit('dry admission failed for slice 1 expected %d got %d attempts %r' %
                     (expected, child.returncode, attempts))
    print('dry admission passed stale IDs and one blank 256 MiB target')


if __name__ == '__main__':
    main()
