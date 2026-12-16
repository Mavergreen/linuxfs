#!/usr/bin/python
# Return only the whole device attached from this exact, newly created file.
import os
import plistlib
import re
import stat
import subprocess
import sys
import tempfile


def fail(message):
    sys.exit(message)


def plist(command):
    return plistlib.readPlistFromString(subprocess.check_output(command))


def whole_devices(record):
    return [e.get('dev-entry') for e in record.get('system-entities', [])
            if re.match(r'^/dev/disk[0-9]+\Z', e.get('dev-entry', ''))]


def verified_device(image, receipt):
    if not stat.S_ISREG(os.lstat(image).st_mode):
        fail('not a regular image file')
    image = os.path.realpath(image)
    attached = whole_devices(plistlib.readPlist(receipt))
    if len(attached) != 1:
        fail('attach receipt did not identify exactly one whole device')
    records = plist(['/usr/bin/hdiutil', 'info', '-plist'])['images']
    matches = [r for r in records if os.path.realpath(r['image-path']) == image]
    if len(matches) != 1 or whole_devices(matches[0]) != attached:
        fail('live image-to-device association does not match attach receipt')
    device = attached[0]
    if sum(whole_devices(r).count(device) for r in records) != 1:
        fail('device association is not unique')
    info = plist(['/usr/sbin/diskutil', 'info', '-plist', device])
    if (info.get('WholeDisk') is not True or info.get('DeviceNode') != device
            or info.get('BusProtocol') != 'Disk Image'
            or info.get('VirtualOrPhysical') == 'Physical'):
        fail('diskutil did not confirm the attached whole disk')
    return device


def guest_marker(run):
    if os.geteuid() != 0 or not re.match(r'^[0-9]+-[0-9]+\Z', run):
        fail('not a root guest invocation with a CI run ID')
    if subprocess.check_output(['/usr/bin/sw_vers', '-productVersion']).strip() != '10.9.5':
        fail('not Mavericks 10.9.5')
    boot = plist(['/usr/sbin/diskutil', 'info', '-plist', '/']).get('ParentWholeDisk', '')
    if not re.match(r'^disk[0-9]+\Z', boot):
        fail('unknown boot disk')
    model = plist(['/usr/sbin/diskutil', 'info', '-plist', boot]).get('MediaName', '')
    if not model.startswith('QEMU HARDDISK'):
        fail('not the QEMU guest boot disk: %s' % model)
    return '/var/run/linuxfs-erase-spike-' + run


def require_guest():
    run = os.environ.get('LINUXFS_ERASE_SPIKE_RUN', '')
    nonce = os.environ.get('LINUXFS_ERASE_SPIKE_NONCE', '')
    if not re.match(r'^[0-9a-f]{64}\Z', nonce):
        fail('missing Linux runner credential')
    fd = os.open(guest_marker(run), os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd) as stream:
        st = os.fstat(stream.fileno())
        if (not stat.S_ISREG(st.st_mode) or st.st_uid != 0 or st.st_mode & 077
                or stream.read(65) != nonce):
            fail('missing or invalid workflow prepare receipt')


def with_device_held(image, receipt, command):
    device = verified_device(image, receipt)
    fd = os.open(device, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        st = os.fstat(fd)
        if (not stat.S_ISBLK(st.st_mode) or verified_device(image, receipt) != device
                or os.stat(device).st_rdev != st.st_rdev):
            fail('attached image could not be pinned and reverified')
        # Our parent holds the vnode until diskutil exits. On 10.9.5 a normal
        # hdiutil detach returned EBUSY and diskutil eject failed with this FD open.
        return subprocess.call(command + [device], stdin=open('/dev/null'), close_fds=True)
    finally:
        os.close(fd)


def report(label, command):
    print('\n=== %s ===' % label)
    sys.stdout.flush()
    try:
        rc = subprocess.call(command, stdin=open('/dev/null'), stderr=subprocess.STDOUT)
    except OSError as err:
        print(err)
        rc = 1
    print('%s exit: %s' % (label, rc))
    sys.stdout.flush()
    return rc


def layout(device, when):
    disk = report(when + ' diskutil list', ['/usr/sbin/diskutil', 'list', device])
    gpt = report(when + ' GPT', ['/usr/sbin/gpt', '-r', 'show', device])
    return disk, gpt


def run_case(fs):
    require_guest()
    if fs not in ('ext4', 'ntfs'):
        fail('unexpected format')
    scratch = tempfile.mkdtemp(prefix='linuxfs-erase-', dir='/var/tmp')
    image, receipt = [os.path.join(scratch, name) for name in ('target.raw', 'attach.plist')]
    fd = os.open(image, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0600)
    try:
        os.ftruncate(fd, 256 * 1024 * 1024)
    finally:
        os.close(fd)
    with open(receipt, 'w') as stream:
        subprocess.check_call(['/usr/bin/hdiutil', 'attach', '-nomount', '-imagekey',
                               'diskimage-class=CRawDiskImage', '-plist', image], stdout=stream)
    device = verified_device(image, receipt)
    # Do not detach by a reusable BSD name. The disposable guest owns cleanup.
    disk, _ = layout(device, 'before')
    if disk:
        return 1
    print('\n=== diskutil eraseDisk (stub must refuse) ===')
    sys.stdout.flush()
    rc = with_device_held(image, receipt, ['/usr/sbin/diskutil', 'eraseDisk', 'EraseSpike-' + fs, 'SPIKETEST', 'GPT'])
    print('diskutil eraseDisk exit: %s' % rc)
    sys.stdout.flush()
    if verified_device(image, receipt) != device:
        return 1
    after_disk, after_gpt = layout(device, 'after')
    return int(not rc or bool(after_disk or after_gpt))


if __name__ == '__main__':
    args = sys.argv[1:]
    if args == ['--check-guest']:
        require_guest()
    elif len(args) == 2 and args[0] == '--erase':
        sys.exit(run_case(args[1]))
    elif len(args) == 2 and not args[0].startswith('--'):
        print(verified_device(*args))
    else:
        fail('unexpected invocation')
