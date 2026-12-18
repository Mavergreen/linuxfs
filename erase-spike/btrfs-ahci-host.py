"""Linux supervisor for one pinned mavericks-vm boot and one disposable AHCI disk."""
import hashlib
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import time

fixture = __import__('btrfs-content-fixture')
root = Path(os.environ['RUNNER_TEMP']) / 'ahci'
launch = 'env -u MVM_IMAGE_KEY -u MVM_TOKEN qemu-system-x86_64 '


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def install(boot, large=False):
    text = boot.read_text()
    require(text.count(launch) == 1 and text.count(fixture.ANCHOR) == 1 and
            text.count(' -daemonize ') == 1, 'unexpected VM launch')
    root.mkdir(mode=0o700)
    script = root / Path(__file__).name
    script.write_bytes(Path(__file__).read_bytes())
    (root / 'btrfs-content-fixture.py').write_bytes(Path(fixture.__file__).read_bytes())
    if large:
        (root / 'btrfs-window.py').write_bytes(Path(__file__).with_name('btrfs-window.py').read_bytes())
    require(re.fullmatch(r'[-/._a-zA-Z0-9]+', str(script)), 'unsafe script path')
    boot.write_text(text.replace(launch, launch.replace('qemu-system-x86_64',
                    'python3 -u %s %s' % (script, 'start-large' if large else 'start'))).replace(' -daemonize ', ' '))


def create(large=False):
    nonce = os.environ['LINUXFS_ERASE_SPIKE_NONCE']
    require(re.fullmatch('[0-9a-f]{64}', nonce), 'invalid run credential')
    flags = os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
    fd = os.open(root / 'raw', flags, 0o600)
    digest = fixture.make_fixture(fd, nonce.encode('ascii'), large)
    os.fchmod(fd, 0o400)
    raw = os.open('/proc/self/fd/%d' % fd, os.O_RDONLY)
    os.close(fd)
    top = os.open(root / 'overlay', flags, 0o600)
    subprocess.run(['qemu-img', 'create', '-f', 'qcow2', '-F', 'raw',
                    '-b', '/proc/self/fd/%d' % raw, '/proc/self/fd/%d' % top],
                   pass_fds=(raw, top), check=True)
    return raw, top, digest


def verify(raw, top, digest, size=fixture.SIZE):
    base, overlay = ['/proc/self/fd/%d' % n for n in (raw, top)]
    require(os.fstat(raw).st_size == size, 'raw length changed')
    with open(base, 'rb') as stream:
        actual = hashlib.file_digest(stream, 'sha256').hexdigest()
    print('raw sha256', actual)
    require(actual == digest, 'raw digest mismatch')
    chain = json.loads(subprocess.check_output(
        ['qemu-img', 'info', '--output=json', '--backing-chain', '-f', 'qcow2', overlay],
        pass_fds=(raw, top)))
    require([(n['filename'], n['format'], n['virtual-size']) for n in chain] ==
            [(overlay, 'qcow2', size), (base, 'raw', size)] and
            chain[0]['backing-filename'] == base and chain[0]['backing-filename-format'] == 'raw'
            and not chain[0].get('snapshots'), 'unexpected backing chain or length')
    subprocess.run(['qemu-img', 'compare', '-f', 'raw', '-F', 'qcow2', base, overlay],
                   pass_fds=(raw, top), check=True)


def options(raw, top):
    return ['-add-fd', 'fd=%d,set=90' % raw, '-add-fd', 'fd=%d,set=91' % top,
            '-blockdev', 'driver=file,node-name=source,filename=/dev/fdset/90,read-only=on',
            '-blockdev', 'driver=raw,node-name=base,file=source,read-only=on',
            '-blockdev', 'driver=file,node-name=changes,filename=/dev/fdset/91',
            '-blockdev', 'driver=qcow2,node-name=scratch,file=changes,backing=base',
            '-device', 'ide-hd,bus=ide.1,drive=scratch,id=ahci-test']


def receive(stream):
    message = json.loads(stream.readline())
    require('error' not in message, str(message))
    return message


def query(stream, command):
    stream.write((json.dumps({'execute': command}) + '\n').encode())
    while True:
        reply = receive(stream)
        if 'return' in reply:
            return reply['return']
        require(reply.get('event') != 'SHUTDOWN', 'premature shutdown')


def check_graph(stream, size=fixture.SIZE):
    disks = [b['inserted'] for b in query(stream, 'query-block')
             if b.get('inserted', {}).get('node-name') == 'scratch']
    require(len(disks) == 1, 'missing AHCI attachment')
    disk = disks[0]
    image = disk['image']
    parent = image['backing-image']
    print('live graph', image['filename'])
    graph = json.loads(image['filename'].removeprefix('json:'))
    require(graph == {'driver': 'qcow2', 'file': {'driver': 'file', 'filename': '/dev/fdset/91'},
                      'backing': {'driver': 'raw', 'file': {'driver': 'file', 'filename': '/dev/fdset/90'}}},
            'wrong live fdsets')
    require(disk['ro'] is False and disk['backing_file_depth'] == 1 and
            image['format'] == 'qcow2' and parent['format'] == 'raw' and
            image['virtual-size'] == parent['virtual-size'] == size and
            'backing-image' not in parent, 'wrong live graph')


def supervise(args, large=False):
    window = __import__('btrfs-window') if large else None
    size = window.SIZE if large else fixture.SIZE
    raw, top, digest = create(large)
    verify(raw, top, digest, size)
    with (Path(os.environ['GITHUB_WORKSPACE']) / 'scout-bin/ahci.sha256').open('x') as out:
        out.write(digest)
    host, child = socket.socketpair()
    command = ['qemu-system-x86_64'] + args + options(raw, top) + [
        '-chardev', 'socket,id=control,fd=%d' % child.fileno(), '-mon', 'chardev=control,mode=control']
    vm = subprocess.Popen(command, pass_fds=(raw, top, child.fileno()))
    child.close()
    try:
        host.settimeout(90)
        stream = host.makefile('rwb', buffering=0)
        require('QMP' in receive(stream), 'missing QMP greeting')
        query(stream, 'qmp_capabilities')
        check_graph(stream, size)
        print('attached to pid', vm.pid)
        (root / 'ready').touch(exist_ok=False)
        while not (root / 'copied').exists():
            require(vm.poll() is None, 'VM exited before copyback')
            time.sleep(1)
        check_graph(stream, size)
        subprocess.run(['ssh', '-F', str(Path.home() / '.ssh/config'), 'mavericks',
                        'sudo -n /sbin/shutdown -h now'], timeout=45, check=True)
        while True:
            event = receive(stream)
            if event.get('event') == 'SHUTDOWN':
                print(event)
                require(event['data']['guest'] is True and
                        event['data']['reason'] == 'guest-shutdown', 'unclean shutdown')
                break
        require(vm.wait(timeout=60) == 0, 'QEMU exit failed')
        print('guest shutdown and exit confirmed for pid', vm.pid)
        verify(raw, top, digest, size)
        if large:
            window.verify_dry(raw, top, root)
    finally:
        if vm.poll() is None:
            vm.terminate()
            vm.wait(timeout=30)


def wait_for(name, seconds):
    for _ in range(seconds):
        if (root / name).exists():
            return
        if (root / 'failed').exists():
            break
        time.sleep(1)
    sys.exit('missing AHCI ' + name)


if __name__ == '__main__':
    mode = sys.argv[1]
    if mode in ('install', 'install-large'):
        install(Path(sys.argv[2]), mode == 'install-large')
    elif mode in ('start', 'start-large'):
        with (root / 'host.log').open('x') as log:
            subprocess.Popen([sys.executable, '-u', __file__, mode.replace('start', 'supervise')] + sys.argv[2:],
                             stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT,
                             start_new_session=True)
        wait_for('ready', 120)
    elif mode in ('supervise', 'supervise-large'):
        try:
            supervise(sys.argv[2:], mode == 'supervise-large')
        except BaseException:
            (root / 'failed').touch()
            raise
        (root / 'passed').touch(exist_ok=False)
    elif mode == 'finish':
        wait_for('ready', 1)
        (root / 'copied').touch(exist_ok=False)
        wait_for('passed', 210)
    else:
        sys.exit('unknown mode')
