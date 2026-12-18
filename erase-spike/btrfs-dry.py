#!/usr/bin/python
"""Dry lock on the first 256 MiB GPT leaf only."""
import os
import stat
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
        pages = []
        for line in output.splitlines(True):
            if line.startswith('SHADOW '):
                pages.append(line)
            else:
                sys.stdout.write(line)
        sys.stdout.flush()
        attempts = [line for line in output.splitlines() if line.startswith('exclusive open attempt ')]
        wanted = [] if expected in (3, 6) else ['exclusive open attempt /dev/r' + names[1]]
        if child.returncode != expected or attempts != wanted or ahci.attest(large=True) != (names, ids):
            sys.exit('dry admission failed for slice 1 expected %d got %d attempts %r' %
                     (expected, child.returncode, attempts))
        if bool(pages) != (expected == 0):
            sys.exit('unexpected memory export status')
        if pages:
            if not stat.S_ISDIR(os.lstat('scout-out').st_mode):
                sys.exit('invalid copyback directory')
            fd = os.open('scout-out/shadow.pages',
                         os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644)
            with os.fdopen(fd, 'wb') as stream:
                os.fchmod(fd, 0o644)
                stream.writelines(pages)
            if not re.match(r'^SHADOW sha256 [0-9a-f]{64}\n\Z', pages[-1]):
                sys.exit('missing memory digest')
            print('memory receipt %s %s' % (os.environ['LINUXFS_ERASE_SPIKE_RUN'],
                                             pages[-1].split()[2]))
    print('dry admission passed stale IDs and one blank 256 MiB target')


if __name__ == '__main__':
    main()
