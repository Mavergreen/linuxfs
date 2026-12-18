#!/usr/bin/python
"""Run only a recorder, even when the real target is accepted."""
import os
import sys

probe = __import__('image-device')
scratch = __import__('check-boot-scratch')


def exercise(authorize, marker_offset=4096):
    calls = []

    def recorder(name):
        calls.append(name)

    def rejected(label, expected):
        try:
            authorize(expected, recorder)
        except (SystemExit, OSError, ValueError) as error:
            if calls:
                sys.exit('%s reached the writer before rejecting: %s' % (label, error))
            print('%s: writer not reached' % label)
        else:
            sys.exit('%s was not rejected' % label)

    identity = scratch.observe_identity(scratch.marker(), marker_offset=marker_offset)
    old_run = os.environ['LINUXFS_ERASE_SPIKE_RUN']
    os.environ['LINUXFS_ERASE_SPIKE_RUN'] = old_run + '0'
    try:
        rejected('missing prepare receipt', identity)
    finally:
        os.environ['LINUXFS_ERASE_SPIKE_RUN'] = old_run
    old_nonce = os.environ['LINUXFS_ERASE_SPIKE_NONCE']
    os.environ['LINUXFS_ERASE_SPIKE_NONCE'] = '0' * 64 if old_nonce != '0' * 64 else '1' * 64
    try:
        rejected('wrong nonce for existing receipt', identity)
    finally:
        os.environ['LINUXFS_ERASE_SPIKE_NONCE'] = old_nonce

    boot = scratch.boot_disk()
    rejected('boot disk', (boot, scratch.registry_id(boot)))
    rejected('stale IOMedia identity', (identity[0], '0x0'))

    marker = scratch.marker()
    image, receipt = scratch.attach_alternate(marker, marker_offset=marker_offset)
    alternate = probe.verified_device(image, receipt)[len('/dev/'):]
    with open('/dev/r' + alternate, 'rb') as raw:
        raw.seek(marker_offset)
        if raw.read(512)[:len(marker)] != marker:
            sys.exit('wrong-transport fixture lacks the valid marker at the tested offset')
    rejected('marked image on wrong transport', (alternate, scratch.registry_id(alternate)))
    image, receipt = scratch.attach_alternate('not-the-scratch-marker')
    replacement = probe.verified_device(image, receipt)[len('/dev/'):]
    rejected('unmarked alternate image', (replacement, scratch.registry_id(replacement)))
    rejected('reassigned BSD name (simulated with two live registry IDs)',
             (replacement, scratch.registry_id(alternate)))
    rejected('absent BSD name', ('disk99999', '0x0'))

    authorize(identity, recorder)
    if calls != [identity[0]]:
        sys.exit('positive control did not record exactly the fresh scratch device')
    print('positive control recorded exactly one call, to ' + identity[0])


if __name__ == '__main__':
    probe.require_guest()
    authorize = __import__('boot-writer').authorize
    if sys.argv[1:] == ['--gap']:
        exercise(lambda a,b: authorize(a,b,marker_offset=18432),marker_offset=18432)
    else:
        exercise(authorize)
