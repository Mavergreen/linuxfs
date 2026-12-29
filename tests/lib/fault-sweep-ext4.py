#!/usr/bin/env python3
# platform: host-agnostic -- E3 mounted Linux FUSE and native ext4 diagnostic
"""Bounded Nth-call E3 sweep on ext4; requires Linux, root, /dev/fuse and loop mounts.

FAULT_OPS and FAULT_NS narrow a diagnostic; defaults: read/write/flush, 1/2/3.
FAULT_OPS=read FAULT_NS=all is a diagnostic of one measured no-fault preflight
range, up to 64 read ordinals. It does not prove every possible call topology.
The full E3 sweep remains open.
Each failed trial keeps its image, fault log, workload outcome and reader logs.
This is a focused E3 slice, not the eight-filesystem release sweep.
"""
import hashlib
import json
import os
import pathlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
LIB = ROOT / 'tests' / 'lib'
LKLFUSE = pathlib.Path(os.environ.get('LKLFUSE', '/work/lklfuse'))
TMP = pathlib.Path(os.environ.get('TMPDIR', '/work/tmp'))
ACTIONS = {'read': ('eio', 'EIO'), 'write': ('enospc', 'ENOSPC'),
           'flush': ('eio', 'EIO')}
DAEMON_FATAL = (b'BUG:', b'Oops:', b'Kernel panic', b'general protection fault',
                b'Call Trace:', b'WARNING:', b'KASAN:', b'UBSAN:', b'KMSAN:',
                b'KCSAN:', b'KFENCE:', b'AddressSanitizer',
                b'UndefinedBehaviorSanitizer', b'LeakSanitizer',
                b'runtime error:', b'DeadlySignal', b'SUMMARY:')


def run(args, timeout=30, log=None, env=None, acceptable=(0,), return_code=False):
    result = subprocess.run([str(a) for a in args], stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, timeout=timeout, env=env)
    if log is not None:
        pathlib.Path(log).write_bytes(result.stdout)
    if result.returncode not in acceptable:
        raise RuntimeError('%s exited %d: %s' %
                           (args[0], result.returncode, result.stdout[-400:].decode('utf-8', 'replace')))
    return (result.returncode, result.stdout) if return_code else result.stdout


def digest(path):
    h = hashlib.sha256()
    with open(path, 'rb') as stream:
        for block in iter(lambda: stream.read(1 << 20), b''):
            h.update(block)
    return h.hexdigest()


def required_manifests(evidence, require_after=False):
    safe = evidence / 'safe.json'
    if not safe.is_file():
        raise ValueError('missing pre-fault survivor manifest safe.json')
    after = evidence / 'after.json'
    if require_after and not after.is_file():
        raise ValueError('missing fsynced post survivor manifest after.json')
    return [safe] + ([after] if after.is_file() else [])


def post_succeeded(record):
    return record.get('post') == {'stage': None, 'error': None, 'done': 4096}


def workload_exit_error(code, record):
    visible = record.get('visible_error')
    if type(visible) is not bool:
        return 'workload outcome has no boolean visible_error'
    expected = 0 if visible else 1
    if code != expected:
        return 'workload exited %s while visible_error=%s requires exit %d' % (
            code, visible, expected)
    return None


def no_fault_count(path, operation):
    with open(path, 'rb') as stream:
        lines = stream.readlines()
    if not lines or not lines[-1].endswith(b'\n'):
        raise ValueError('missing or incomplete all-N preflight fault log')
    for ordinal, line in enumerate(lines, 1):
        expected = ('%d %s NO_FAULT\n' % (ordinal, operation)).encode('ascii')
        if line != expected:
            raise ValueError('invalid all-N preflight call at ordinal %d: %r' %
                             (ordinal, line))
    if len(lines) > 64:
        raise ValueError('all-N preflight reached %d calls, above the 64-call bound' % len(lines))
    return len(lines)


def validate_preflight(record, count, folder):
    required_manifests(folder)
    if not (folder / 'after.json').is_file():
        raise ValueError('missing post-fault survivor manifest after.json')
    target = record.get('target', {})
    post = record.get('post', {})
    calls = record.get('fault_calls', {})
    if (record.get('operation') != 'read' or record.get('visible_error') is not False or
            target.get('stage') is not None or target.get('error') is not None or
            target.get('done') != 4096 or target.get('bytes_match') is not True or
            not target.get('sha256') or target['sha256'] != target.get('expected_sha256') or
            post.get('stage') is not None or post.get('error') is not None or
            post.get('done') != 4096 or
            record.get('followup') != [['open', 'ok', None], ['fsync', 'ok', None],
                                       ['close', 'ok', None]] or
            not (0 < calls.get('after_target', 0) <=
                 calls.get('after_followup', -1) <= calls.get('after_post', -1) == count)):
        raise RuntimeError('all-N preflight did not complete safely and account for every read')


def mounted(path):
    return (' ' + str(path) + ' ').encode() in pathlib.Path('/proc/mounts').read_bytes()


def clean_exit(code, was_mounted, was_alive, output, image):
    if not was_mounted or not was_alive:
        return False
    if any(mark in output for mark in DAEMON_FATAL):
        return False
    if code == 0:
        return True
    warning = ('lklfuse: %s: not all that was changed is on the disk: '
               'check the volume, and save again what was saved last' % image).encode()
    return code == 1 and warning in output.splitlines()


def recovered_read(record, detail, nth):
    """Accept only the measured ext4 same-span EIO retry before target return."""
    target = record['target']
    if (record['operation'] != 'read' or target.get('error') is not None or
            target.get('done') != 4096 or target.get('bytes_match') is not True or
            not target.get('sha256') or target['sha256'] != target.get('expected_sha256')):
        return False
    try:
        with open(detail, encoding='ascii') as stream:
            lines = [line.split() for line in stream]
        calls = []
        for ordinal, fields in enumerate(lines, 1):
            if len(fields) != 6 or fields[0] != str(ordinal) or fields[1] != 'read':
                return False
            calls.append(tuple(int(field) for field in fields[2:]))
        through = record['fault_calls']['after_target']
        if not isinstance(through, int) or not (1 <= nth < through <= len(calls)):
            return False
        failed, retry = calls[nth - 1:nth + 1]
        offset, length, returned, error = failed
        return (length == 4096 and returned == -1 and error == 5 and
                retry == (offset, length, length, 0))
    except (OSError, ValueError, KeyError, TypeError, UnicodeError):
        return False


def outcome_error(record, detail=None, nth=None):
    post = record.get('post', {})
    if post.get('error') is None and not post_succeeded(record):
        return 'post operation reported incomplete success'
    target = record['target']
    if record['operation'] == 'read' and target['error'] is None and target.get('bytes_match') is not True:
        return 'target read returned wrong bytes: got %s, expected %s' % (
            target.get('sha256'), target.get('expected_sha256'))
    if record.get('visible_error') is not True:
        if detail is not None and nth is not None and recovered_read(record, detail, nth):
            return None
        return 'target, next fsync and post fsync reported no injected error'
    return None


class Daemon:
    def __init__(self, image, point, logfile, extra):
        self.image, self.point, self.logfile = image, point, logfile
        self.output = open(logfile, 'wb')
        env = dict(os.environ, **extra)
        self.process = subprocess.Popen([str(LKLFUSE), '-f', '-o', 'type=ext4',
                                         str(image), str(point)], stdout=self.output,
                                        stderr=subprocess.STDOUT, env=env,
                                        start_new_session=True)

    def ready(self):
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            if mounted(self.point):
                return
            if self.process.poll() is not None:
                break
            time.sleep(.1)
        raise RuntimeError('lklfuse did not mount (exit %s)' % self.process.poll())

    def stop(self, allow_warning=False):
        was_mounted = mounted(self.point)
        was_alive = self.process.poll() is None
        try:
            if was_mounted:
                run(['fusermount3', '-u', self.point], 10)
            try:
                code = self.process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                os.killpg(self.process.pid, signal.SIGTERM)
                code = self.process.wait(timeout=5)
                raise RuntimeError('lklfuse did not exit after unmount (exit %d)' % code)
            if mounted(self.point):
                raise RuntimeError('FUSE mount remains after daemon exit')
            if not clean_exit(code, was_mounted, was_alive,
                              pathlib.Path(self.logfile).read_bytes(), self.image):
                raise RuntimeError('lklfuse exited %d without a clean post-unmount result' % code)
            if code and not allow_warning:
                raise RuntimeError('lklfuse exited %d during an unmodified mount' % code)
            return code
        finally:
            if self.process.poll() is None:
                os.killpg(self.process.pid, signal.SIGKILL)
                self.process.wait(timeout=5)
            self.output.close()


def native_check(image, point, folder, evidence, require_after=False):
    manifests = required_manifests(evidence, require_after=require_after)
    run(['e2fsck', '-E', 'journal_only', '-y', image], 30, folder / 'journal.log', acceptable=(0, 1))
    checker = folder / 'checker.log'
    run(['e2fsck', '-fn', image], 30, checker, env=dict(os.environ, LC_ALL='C'))
    # Measured on ext4 N5: e2fsck 1.47.2 exited 0 after "Free inodes count wrong ... Fix? no".
    # Its status alone cannot certify the image; an unanswered repair prompt is red.
    if any(line.rstrip().endswith(b'? no') for line in checker.read_bytes().splitlines()):
        raise RuntimeError('e2fsck -fn reported an unresolved repair in %s' % checker)
    before = digest(image)
    run(['mount', '-t', 'ext4', '-o', 'ro,loop', image, point], 20, folder / 'native-mount.log')
    try:
        for manifest in manifests:
            run([sys.executable, '-B', LIB / 'fsmodel-readback.py', manifest, point],
                30, folder / (manifest.stem + '-readback.log'))
    finally:
        run(['umount', point], 15, folder / 'native-unmount.log')
    if digest(image) != before:
        raise RuntimeError('native read-only mount changed image')


def discover_read_ordinals(work, baseline, fuse, native, prep):
    folder = work / 'read-all-preflight'
    folder.mkdir()
    image = folder / 'image.img'
    run(['cp', '--sparse=always', baseline, image])
    run(['cp', prep / 'safe.json', folder / 'safe.json'])
    fault_log = folder / 'fault.log'
    arm = folder / 'arm'
    extra = {'LINUXFS_FAULT_IMAGE': str(image), 'LINUXFS_FAULT_LOG': str(fault_log),
             'LINUXFS_FAULT_ARM': str(arm), 'LINUXFS_FAULT_OP': 'read',
             'LINUXFS_FAULT_N': '999999', 'LINUXFS_FAULT_ACTION': 'eio',
             'LINUXFS_FAULT_DETAIL_LOG': str(folder / 'read-detail.log'),
             'LD_PRELOAD': str(work / 'fault.so')}
    daemon = Daemon(image, fuse, folder / 'daemon.log', extra)
    try:
        daemon.ready()
        run([sys.executable, '-B', LIB / 'fault-workload.py', 'exercise', fuse,
             arm, folder, 'read', fault_log, 999999], 30, folder / 'workload.log',
            acceptable=(1,))
    finally:
        daemon.stop()
    with open(folder / 'outcome.json') as stream:
        record = json.load(stream)
    count = no_fault_count(fault_log, 'read')
    validate_preflight(record, count, folder)
    run(['cp', '--sparse=always', image, folder / 'before-check.img'])
    native_check(image, native, folder, folder)
    image.unlink()
    (folder / 'before-check.img').unlink()
    return list(range(1, count + 1))


def main():
    if os.uname().sysname != 'Linux' or os.geteuid() != 0 or not pathlib.Path('/dev/fuse').exists():
        print('fault-sweep-ext4: Linux root with /dev/fuse required', file=sys.stderr)
        return 77
    if not LKLFUSE.is_file() or not os.access(LKLFUSE, os.X_OK):
        print('fault-sweep-ext4: lklfuse missing: %s' % LKLFUSE, file=sys.stderr)
        return 2
    ops = os.environ.get('FAULT_OPS', 'read write flush').split()
    ns_text = os.environ.get('FAULT_NS', '1 2 3')
    all_mode = ns_text.strip() == 'all'
    ns = [] if all_mode else [int(item) for item in ns_text.split()]
    control = os.environ.get('FAULT_READ_CONTROL', '')
    if not ops or set(ops) - set(ACTIONS) or (not all_mode and
            (not ns or any(n < 1 for n in ns))):
        raise ValueError('invalid FAULT_OPS or FAULT_NS')
    if all_mode and (ops != ['read'] or control):
        raise ValueError('FAULT_NS=all currently requires FAULT_OPS=read without a control')
    if control and (control not in ('sticky', 'poison') or ops != ['read']):
        raise ValueError('read control requires FAULT_OPS=read and sticky or poison')
    TMP.mkdir(parents=True, exist_ok=True)
    work = pathlib.Path(tempfile.mkdtemp(prefix='fault-sweep.', dir=TMP))
    fuse = pathlib.Path(tempfile.mkdtemp(prefix='fault-fuse.', dir='/tmp'))
    native = pathlib.Path(tempfile.mkdtemp(prefix='fault-native.', dir='/tmp'))
    fuse.chmod(0o755)
    failed = 0
    complete = False
    try:
        run([os.environ.get('CC', 'cc'), '-std=gnu99', '-Wall', '-Wextra', '-Werror',
             '-fPIC', '-shared', '-o', work / 'fault.so', LIB / 'fault-shim.c',
             '-ldl', '-pthread'], 30, work / 'compile.log')
        baseline = work / 'baseline.img'
        run(['truncate', '-s', '128M', baseline])
        run(['mkfs.ext4', '-q', '-F', baseline], 30, work / 'mkfs.log')
        prep = work / 'prepared'
        prep.mkdir()
        daemon = Daemon(baseline, fuse, prep / 'daemon.log', {})
        try:
            daemon.ready()
            run([sys.executable, '-B', LIB / 'fault-workload.py', 'prepare', fuse, prep],
                30, prep / 'workload.log')
        finally:
            daemon.stop()
        run(['e2fsck', '-fn', baseline], 30, prep / 'checker.log')
        native_check(baseline, native, prep, prep)
        print('ok 1 - prepared E2 workload survives native ext4 readback', flush=True)
        count = 1
        for operation in ops:
            action, result = ACTIONS[operation]
            if all_mode:
                ns = discover_read_ordinals(work, baseline, fuse, native, prep)
                print('# diagnostic: read preflight observed %d calls; native survivors pass; '
                      'other call topologies remain open' % len(ns),
                      flush=True)
            for nth in ns:
                if all_mode and shutil.disk_usage(work).free < 512 * 1024 * 1024:
                    raise RuntimeError('less than 512 MiB free before all-N trial; prior cuts retained')
                count += 1
                folder = work / ('%s-%d' % (operation, nth))
                folder.mkdir()
                image = folder / 'image.img'
                run(['cp', '--sparse=always', baseline, image])
                run(['cp', prep / 'safe.json', folder / 'safe.json'])
                arm = folder / 'arm'
                extra = {'LINUXFS_FAULT_IMAGE': str(image),
                         'LINUXFS_FAULT_LOG': str(folder / 'fault.log'),
                         'LINUXFS_FAULT_ARM': str(arm),
                         'LINUXFS_FAULT_OP': operation,
                         'LINUXFS_FAULT_N': str(nth),
                         'LINUXFS_FAULT_ACTION': action,
                         'LD_PRELOAD': str(work / 'fault.so')}
                if operation == 'read':
                    extra['LINUXFS_FAULT_DETAIL_LOG'] = str(folder / 'read-detail.log')
                    if control:
                        extra['LINUXFS_FAULT_READ_CONTROL'] = control
                error = None
                exercise_rc = None
                post_ok = False
                daemon = Daemon(image, fuse, folder / 'daemon.log', extra)
                try:
                    daemon.ready()
                    exercise_rc, _ = run([sys.executable, '-B', LIB / 'fault-workload.py',
                                          'exercise', fuse, arm, folder, operation,
                                          folder / 'fault.log', nth], 30,
                                         folder / 'workload.log', acceptable=(0, 1),
                                         return_code=True)
                except (OSError, RuntimeError, subprocess.TimeoutExpired) as issue:
                    if not (folder / 'outcome.json').exists():
                        error = issue
                finally:
                    try:
                        daemon.stop(allow_warning=True)
                    except (OSError, RuntimeError, subprocess.TimeoutExpired) as issue:
                        error = error or issue
                outcome = folder / 'outcome.json'
                if outcome.is_file():
                    try:
                        with open(outcome) as stream:
                            record = json.load(stream)
                            post_ok = post_succeeded(record)
                            verdict = outcome_error(record,
                                                    folder / 'read-detail.log' if operation == 'read' else None,
                                                    nth if operation == 'read' else None)
                        status_verdict = workload_exit_error(exercise_rc, record)
                        if status_verdict:
                            error = RuntimeError((str(error) + '; ' if error else '') + status_verdict)
                        if verdict:
                            error = RuntimeError((str(error) + '; ' if error else '') + verdict)
                    except (OSError, ValueError, KeyError, TypeError) as issue:
                        error = RuntimeError('invalid workload outcome: %s' % issue)
                else:
                    error = error or RuntimeError('missing workload outcome.json')
                try:
                    if control:
                        command = [sys.executable, '-B', LIB / 'fault-log.py', 'verify-control',
                                   folder / 'fault.log', folder / 'read-detail.log', nth, control]
                    else:
                        command = [sys.executable, '-B', LIB / 'fault-log.py', 'verify',
                                   folder / 'fault.log', operation, nth, action, result]
                    run(command, 10, folder / 'verify.log')
                except (OSError, RuntimeError, subprocess.TimeoutExpired) as issue:
                    error = issue
                try:
                    run(['cp', '--sparse=always', image, folder / 'before-check.img'])
                    native_check(image, native, folder, folder, require_after=post_ok)
                except (OSError, RuntimeError, subprocess.TimeoutExpired) as issue:
                    error = error or issue
                if error:
                    failed += 1
                    print('not ok %d - %s N=%d: %s' % (count, operation, nth, error), flush=True)
                    print('# REPLAY: FAULT_OPS=%s FAULT_NS=%d sh tests/fault-sweep-ext4-linux.sh' %
                          (operation, nth), flush=True)
                    print('# evidence: %s' % folder, flush=True)
                else:
                    print('ok %d - %s N=%d reports fault and retains fsynced survivors%s' %
                          (count, operation, nth, ' (controlled %s retry)' % control if control else ''),
                          flush=True)
                    if control:
                        print('# control evidence: %s' % folder, flush=True)
                    elif all_mode:
                        image.unlink()
                        (folder / 'before-check.img').unlink()
                    else:
                        shutil.rmtree(folder)
        print('1..%d' % count)
        complete = True
    finally:
        if mounted(native):
            run(['umount', native], 15)
        if mounted(fuse):
            run(['fusermount3', '-uz', fuse], 15)
        if not mounted(native):
            native.rmdir()
        if not mounted(fuse):
            fuse.rmdir()
        if failed or not complete or control or all_mode:
            print('# retained %s' % work, flush=True)
        else:
            shutil.rmtree(work)
    return bool(failed)


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (OSError, RuntimeError, ValueError, subprocess.TimeoutExpired) as error:
        print('not ok - fault-sweep-ext4: %s' % error, file=sys.stderr)
        sys.exit(1)
