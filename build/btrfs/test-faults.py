# platform: macOS-only -- exercises Darwin formatter test binaries
"""Use the dedicated --test-faults build. A failed build must emit no bytes."""
import os
import subprocess
import sys

for fault in ('cleanup-search', 'cleanup-after-removal', 'foreign-stripe',
              'missing-device-item', 'duplicate-device-item', 'final-short-write',
              'final-write-enospc', 'final-primary-flush', 'teardown-flush'):
    run = subprocess.run([sys.argv[1], '268394496', 'Test'],
                         env=dict(os.environ, BTRFS_SCOUT_FAULT=fault),
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if (run.returncode != 3 or run.stdout or
            ('fault reached: '+fault+'\n').encode() not in run.stderr):
        raise ValueError((fault,run.returncode,len(run.stdout),run.stderr[:256]))
    print(fault, 'refused before output')
