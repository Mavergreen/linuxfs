#!/usr/bin/python
"""Invoke the refusing formatter only through the fixed CI scratch binding."""
import os
import subprocess
import sys

probe = __import__('image-device')
scratch = __import__('check-boot-scratch')


def authorize(expected, writer, marker_offset=4096):
    probe.require_guest()
    if scratch.observe_identity(scratch.marker(), marker_offset=marker_offset) != expected:
        sys.exit('scratch marker, BSD name or IOMedia identity changed')
    # Do not hold a device FD over diskutil's exclusive open. The pinned QEMU
    # boot configuration presents the marked image on a fixed SATA port with
    # no monitor or QMP control channel. No in-guest media can replace that IDE
    # disk by ejecting it (measured in run 49824918605). This is not a host guard.
    return writer(expected[0])


def main(fs, observe=False):
    probe.require_guest()
    if fs not in ('ext4', 'ntfs', 'f2fs', 'apfs', 'btrfs'):
        sys.exit('unexpected Erase format')
    offset = 18432 if observe else 4096
    expected = scratch.observe_identity(scratch.marker(), marker_offset=offset)
    device = '/dev/' + expected[0]
    if any(probe.layout(device, 'before')):
        return 1

    if observe:
        if fs != 'btrfs':
            sys.exit('unexpected observer format')
        run = os.environ['LINUXFS_ERASE_SPIKE_RUN']
        fd = os.open('/var/db/linuxfs-btrfs-observe-' + run,
                     os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_EXCL, 0o600)
        with os.fdopen(fd, 'w') as stream:
            stream.write('%s %s' % expected)
        print('before identity %s %s' % expected)

    volume = observe

    def erase(name):
        if volume:
            import re
            rows = subprocess.check_output(['/usr/sbin/gpt', '-r', 'show', device]).splitlines()
            parts = [row for row in rows if 'GPT part -' in row]
            if len(parts) != 1 or not re.match(
                    r'^\s*40\s+524208\s+1\s+GPT part - 0FC63DAF-8483-4772-8E79-3D69D8477DE4\s*$', parts[0]):
                sys.exit('unexpected prior GPT')
            leaf = device + 's1'
            info = probe.plist(['/usr/sbin/diskutil', 'info', '-plist', leaf])
            if (info.get('ParentWholeDisk') != name or info.get('DeviceNode') != leaf or
                    info.get('TotalSize') != 268394496 or info.get('MountPoint') or
                    scratch.observe_identity(scratch.marker(), marker_offset=offset) != expected):
                sys.exit('unexpected prior slice')
            print('observing eraseVolume on ' + leaf)
            sys.stdout.flush()
            return subprocess.call(['/usr/sbin/diskutil', 'eraseVolume', 'EraseSpike-btrfs',
                                    'SPIKETEST', leaf], stdin=open('/dev/null'), close_fds=True)
        print('\n=== diskutil eraseDisk (stub must refuse) ===')
        sys.stdout.flush()
        return subprocess.call(['/usr/sbin/diskutil', 'eraseDisk', 'EraseSpike-' + fs,
                                'SPIKETEST', 'GPT', '/dev/' + name],
                               stdin=open('/dev/null'), close_fds=True)

    rc = authorize(expected, erase, marker_offset=offset)
    print('diskutil %s exit: %s' % ('eraseVolume' if volume else 'eraseDisk', rc))
    sys.stdout.flush()
    # GPT writes may overwrite the on-disk nonce; no later operation may write.
    if expected[0] == scratch.boot_disk() or scratch.registry_id(expected[0]) != expected[1]:
        sys.exit('scratch registry identity changed before after-layout capture')
    if observe:
        print('after identity %s %s %s' % (expected[0], scratch.registry_id(expected[0]),
                                          scratch.registry_id(expected[0] + 's1')))
        sys.stdout.flush()
    after = probe.layout(device, 'after')
    if observe and rc and not any(after):
        # Capture the fixed, nonboot slice for comparison to the held digest.
        if expected[0] == scratch.boot_disk() or scratch.registry_id(expected[0]) != expected[1]:
            sys.exit('changed scratch after observation')
        source = os.open('/dev/r'+expected[0]+'s1', os.O_RDONLY | os.O_NOFOLLOW)
        out = os.open('erase-spike-out/held.img',os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,0o600)
        with os.fdopen(source,'rb') as src, os.fdopen(out,'wb') as dst:
            remaining = 268394496
            while remaining:
                data = src.read(min(remaining,131072))
                if not data:
                    sys.exit('short scratch read')
                dst.write(data)
                remaining -= len(data)
            os.fchown(dst.fileno(),int(os.environ['SUDO_UID']),int(os.environ['SUDO_GID']))
    return int(not rc or any(after))


if __name__ == '__main__':
    if sys.argv[1:] == ['btrfs', '--observe']:
        sys.exit(main('btrfs', True))
    if len(sys.argv) != 2:
        sys.exit('usage: boot-writer.py ext4|ntfs|f2fs|apfs|btrfs')
    sys.exit(main(sys.argv[1]))
