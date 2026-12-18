#!/usr/bin/python
"""Only the two preattested raw GPT leaves in the fixed AHCI guest."""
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
    names, ids = ahci.attest()
    # Vary one expected ID at a time. Neither stale receipt can reach O_RDWR.
    controls = ((1, ids[2], ids[1], 6), (1, ids[0], ids[2], 3),
                (1, ids[0], ids[1], 0), (2, ids[0], ids[2], 4))
    for index, parent, leaf, expected in controls:
        if ahci.attest() != (names, ids):
            sys.exit('fixture changed before dry admission')
        child = subprocess.Popen(['./scout-bin/btrfs-dry', names[0], str(index),
                                  parent, leaf, ids[3-index], digest, ids[0], ids[index]], stdout=subprocess.PIPE)
        output = child.communicate()[0]
        sys.stdout.write(output)
        sys.stdout.flush()
        attempts = [line for line in output.splitlines() if line.startswith('exclusive open attempt ')]
        wanted = [] if expected in (3, 6) else ['exclusive open attempt /dev/r' + names[index]]
        if child.returncode != expected or attempts != wanted or ahci.attest() != (names, ids):
            sys.exit('dry admission failed for slice %d expected %d got %d attempts %r' %
                     (index, expected, child.returncode, attempts))
    print('dry admission passed stale-ID, blank and exact nonblank controls')


if __name__ == '__main__':
    main()
