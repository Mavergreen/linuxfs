# platform: host-agnostic -- checks the listing.py and races.py oracles without a mounted filesystem
from __future__ import print_function
import errno, os, sys, unittest
import listing, races


class Guards(unittest.TestCase):
    def test_deadline_does_not_wait_for_a_stuck_worker(self):
        class Stuck(object):
            def poll(self):
                return None
        with self.assertRaises(listing.Stuck):
            listing.wait_for_worker(Stuck(), 0)


    def test_workers_refuse_before_open(self):
        for module, argv in [(listing, ['--role', 'delete', 'D', 'S', 'ARG']),
                             (races, ['--run', 'D', 'link', 'M', '0', '1'])]:
            mac = module.MAC
            flag = os.environ.pop('LINUXFS_DISPOSABLE_GUEST', None)
            module.MAC = True
            module.open = lambda *args: self.fail('opened worker input')
            try:
                with self.assertRaises(SystemExit) as caught:
                    module.main(argv)
                self.assertEqual(caught.exception.code, 77)
            finally:
                module.MAC = mac
                del module.open
                if flag is not None:
                    os.environ['LINUXFS_DISPOSABLE_GUEST'] = flag


class Listings(unittest.TestCase):
    def test_static_directory_does_not_exempt_churn(self):
        self.assertTrue(listing.wrong(['.', '..', 'never-churn-made'], []))
        self.assertTrue(listing.wrong(['.', '..', '0000-churn-12345678'], []))

    def test_churn_duplicates_and_names_never_made_are_rejected(self):
        name = '0000-churn-12345678'
        self.assertTrue(listing.wrong(['.', '..', name, name], [], changing=True))
        reader = {'threads': [3], 'intervals': [[1, 4]], 'seen_churn': [name]}
        changer = {'interval': [2, 3], 'create': 20, 'delete': 20, 'rename': 20}
        self.assertTrue(listing.worker_error({'list': [reader], 'churn': [dict(changer, made=[])]}, 1, 1, 1))
        self.assertFalse(listing.worker_error({'list': [reader], 'churn': [dict(changer, made=[name])]}, 1, 1, 1))

    def test_gone_folder_allows_missing_but_not_duplicate_or_fabricated_names(self):
        keep = ['keep']
        self.assertFalse(listing.wrong(['.'], keep, changing=True, may_missing=True))
        self.assertTrue(listing.wrong(['.', '.', 'keep'], keep, changing=True, may_missing=True))
        self.assertTrue(listing.wrong(['.', 'alien'], keep, changing=True, may_missing=True))

    def test_one_crash_cannot_be_hidden_by_successful_readers(self):
        started = []
        original, ready = listing.whole, listing.ready
        def crashed(*args):
            raise RuntimeError('crashed reader')
        listing.whole, listing.ready = crashed, started.append
        try:
            result = listing.role_list(os.path.dirname(__file__), __file__,
                                       dict(one=False, k=0, keep=os.listdir(os.path.dirname(__file__)), threads=2))
        finally:
            listing.whole, listing.ready = original, ready
        self.assertIn('crashed reader', str(result))
        self.assertTrue(started)
        self.assertTrue(listing.worker_error({'list': [result]}, 1, 2, 0))

    def test_missing_or_idle_workers(self):
        good = {'threads': [4, 3], 'bad': 0, 'intervals': [[1, 4], [2, 5]]}
        changes = {'interval': [2, 4], 'delete': 50, 'create': 100, 'rename': 50}
        said = {'list': [good, good], 'churn': [changes, changes]}
        self.assertFalse(listing.worker_error(said, 2, 2, 2))
        self.assertTrue(listing.worker_error(said, 3, 2, 2))
        said['list'][1] = dict(good, threads=[100, 1])
        self.assertTrue(listing.worker_error(said, 2, 2, 2))
        said['list'][1] = good
        said['churn'][1] = dict(changes, rename=1)
        self.assertTrue(listing.worker_error(said, 2, 2, 2))

    def test_command_phase_needs_listing_and_churn_during_command(self):
        reader = {'threads': [3], 'intervals': [[1, 4]], 'command_lists': 0}
        changer = {'interval': [2, 3], 'create': 20, 'delete': 20, 'rename': 20, 'command_ops': 0}
        said = {'list': [reader], 'churn': [changer]}
        self.assertTrue(listing.worker_error(said, 1, 1, 1, command=True))
        reader['command_lists'] = 2
        self.assertTrue(listing.worker_error(said, 1, 1, 1, command=True))
        changer['command_ops'] = 3
        self.assertFalse(listing.worker_error(said, 1, 1, 1, command=True))

    def test_command_results_keep_all_leftovers_and_nonbenign_failures(self):
        self.assertTrue(listing.command_problem('find', 0, '', ['churn-left']))
        self.assertTrue(listing.command_problem('cp', 1, 'Permission denied', []))
        self.assertTrue(listing.command_problem('cp', 0, 'Permission denied', []))
        self.assertTrue(listing.command_problem('find', 1, 'I/O error', []))
        self.assertTrue(listing.command_problem('find', 1, 'No such file or directory', []))
        self.assertTrue(listing.command_problem('cp', 1, 'cp: Permission denied; No such file or directory', []))
        self.assertTrue(listing.command_problem('find', 1, 'find: Permission denied; No such file or directory', []))
        self.assertTrue(listing.command_problem('cp', 0,
                        "cp: cannot stat '/tmp/does-not-exist': No such file or directory", []))
        self.assertTrue(listing.command_problem('find', 0,
                        "find: '/tmp/does-not-exist': No such file or directory", []))
        self.assertTrue(listing.command_problem('cp', 0, '\n', []))
        self.assertTrue(listing.command_problem('find', 0, '\n', []))
        self.assertTrue(listing.command_problem('rm', 0, 'Permission denied', []))
        self.assertTrue(listing.command_problem('rm', 0, '\n', []))
        reason = listing.command_problem('find', 1, 'Permission denied ' + 'x' * 250 + ' END', [])
        self.assertIn('END', reason)

    def test_linux_missing_path_messages_are_exact(self):
        old = listing.MAC
        listing.MAC = False
        try:
            self.assertTrue(listing.command_problem('cp', 1,
                            "cp: cannot stat '/tmp/cmd/0000-keep-000000': No such file or directory", [], '/tmp/cmd'))
            self.assertTrue(listing.command_problem('find', 1,
                            "find: '/tmp/cmd': No such file or directory", [], '/tmp/cmd'))
            self.assertTrue(listing.command_problem('cp', 1,
                            "cp: cannot stat '/tmp/cmd/0000-churn-12345678': No such file or directory", [], '/tmp/cmd'))
            self.assertTrue(listing.command_problem('cp', 1,
                            "cp: cannot stat '/tmp/cmd/0000-churn-12345678': No such file or directory", [],
                            '/tmp/cmd', {'0000-churn-87654321'}))
            self.assertTrue(listing.command_problem('find', 1,
                            "find: '/tmp/cmd/0000-churn-12345678': No such file or directory", [], '/tmp/cmd'))
            self.assertFalse(listing.command_problem('cp', 1,
                             "cp: cannot stat '/tmp/cmd/0000-churn-12345678': No such file or directory", [],
                             '/tmp/cmd', {'0000-churn-12345678'}))
            self.assertFalse(listing.command_problem('find', 1,
                             "find: '/tmp/cmd/0000-churn-12345678': No such file or directory", [],
                             '/tmp/cmd', {'0000-churn-12345678'}))
            self.assertFalse(listing.command_problem('find', 1,
                             "find: cannot delete '/tmp/cmd/0000-churn-12345678': No such file or directory", [],
                             '/tmp/cmd', {'0000-churn-12345678'}))
            self.assertTrue(listing.command_problem('find', 0,
                            "find: cannot delete '/tmp/cmd/0000-churn-12345678': No such file or directory", [],
                            '/tmp/cmd', {'0000-churn-12345678'}))
            self.assertTrue(listing.command_problem('find', 1,
                            "find: '/tmp/other/0000-churn-12345678': No such file or directory", [], '/tmp/cmd'))
            self.assertTrue(listing.command_problem('cp', 1,
                            "cp: cannot stat '/tmp/cmd/0000-churn-12345678': No such file or directory", []))
            self.assertTrue(listing.command_problem('cp', 1,
                            "cp: cannot stat '/tmp/x': Permission denied; No such file or directory", []))
        finally:
            listing.MAC = old

    def test_mac_missing_path_messages_are_exact(self):
        old = listing.MAC
        listing.MAC = True
        try:
            self.assertTrue(listing.command_problem('cp', 1,
                            'cp: /private/tmp/cmd/0000-keep-000000: No such file or directory', [], '/private/tmp/cmd'))
            self.assertTrue(listing.command_problem('find', 1,
                            'find: /private/tmp/cmd: No such file or directory', [], '/private/tmp/cmd'))
            self.assertTrue(listing.command_problem('cp', 1,
                            'cp: /private/tmp/cmd/0000-churn-12345678: No such file or directory', [], '/private/tmp/cmd'))
            self.assertTrue(listing.command_problem('find', 1,
                            'find: /private/tmp/cmd/0000-churn-12345678: No such file or directory', [], '/private/tmp/cmd'))
            self.assertFalse(listing.command_problem('cp', 1,
                             'cp: /private/tmp/cmd/0000-churn-12345678: No such file or directory', [],
                             '/private/tmp/cmd', {'0000-churn-12345678'}))
            self.assertFalse(listing.command_problem('find', 1,
                             'find: /private/tmp/cmd/0000-churn-12345678: No such file or directory', [],
                             '/private/tmp/cmd', {'0000-churn-12345678'}))
            self.assertFalse(listing.command_problem('find', 0,
                             'find: -delete: unlink(/private/tmp/cmd/0000-churn-12345678): No such file or directory', [],
                             '/private/tmp/cmd', {'0000-churn-12345678'}))
            self.assertTrue(listing.command_problem('find', 0,
                            'find: -delete: unlink(/private/tmp/cmd/0000-churn-12345678): No such file or directory',
                            ['0000-keep-000000'], '/private/tmp/cmd', {'0000-churn-12345678'}))
            self.assertTrue(listing.command_problem('find', 0,
                            'find: -delete: unlink(/private/tmp/cmd/0000-churn-12345678): No such file or directory\nPermission denied',
                            [], '/private/tmp/cmd', {'0000-churn-12345678'}))
            self.assertTrue(listing.command_problem('find', 1,
                            'find: /private/tmp/other/0000-churn-12345678: No such file or directory', [], '/private/tmp/cmd'))
            self.assertTrue(listing.command_problem('cp', 1,
                            'cp: /private/tmp/x: Permission denied; No such file or directory', []))
            self.assertTrue(listing.command_problem('find', 0,
                            'find: /private/tmp/linuxfs-listing-does-not-exist: No such file or directory', []))
        finally:
            listing.MAC = old


class Window(unittest.TestCase):
    def test_no_time_no_credit(self):
        original = listing.ready, listing.touch, os.rename, os.unlink
        listing.ready = listing.touch = os.rename = os.unlink = lambda *args: None
        try:
            reader = listing.role_list(os.path.dirname(__file__), __file__,
                                      dict(one=False, k=0, keep=[], threads=1, timed=True))
            changer = listing.role_churn('D', __file__, dict(seed=1, most=10, timed=True))
        finally:
            listing.ready, listing.touch, os.rename, os.unlink = original
        self.assertEqual((reader['lists'], changer['create']), (0, 0))

    def test_nonoverlap(self):
        reader = dict(threads=[3], intervals=[[1, 2]])
        changer = dict(create=40, rename=20, delete=20, interval=[3, 4])
        said = {'list': [reader], 'churn': [changer]}
        self.assertTrue(listing.worker_error(said, 1, 1, 1))
        reader['intervals'] = [[2, 5]]
        self.assertFalse(listing.worker_error(said, 1, 1, 1))

    def test_empty_deletion(self):
        for workers in ([], [dict(deleted=0, overlap=True)], [dict(deleted=3, overlap=False)]):
            self.assertTrue(listing.worker_error({'delete': workers}, 0, 1, 0, 1))
        self.assertFalse(listing.worker_error({'delete': [dict(deleted=1, overlap=True)]}, 0, 1, 0, 1))

    def test_find_must_be_alive_when_deletion_reported(self):
        class Workers(object):
            stopfile = 'S'
            def begin(self):
                events.append('start')
        class Find(object):
            def __init__(self, *args, **kwargs):
                events.append('launch')
                self.returncode = 0
            def poll(self):
                return polls.pop(0) if polls else 0
        saved = listing.subprocess.Popen, listing.touch, os.path.exists
        listing.subprocess.Popen, listing.touch = Find, lambda path: None
        os.path.exists = lambda path: path == 'S.deleted'
        try:
            for polls, expected in [([None, 0], False), ([None, None, 0], True)]:
                events = []
                workers = Workers()
                listing.command(['find'], workers)
                self.assertEqual(events, ['launch', 'start'])
                self.assertEqual(workers.overlap, expected)
        finally:
            listing.subprocess.Popen, listing.touch, os.path.exists = saved

    def test_io_error_during_delete(self):
        def fail(path):
            raise OSError(errno.EIO, 'unlink')
        original = listing.await_start, os.listdir, os.unlink
        listing.await_start, os.listdir, os.unlink = lambda path: None, lambda path: ['0000-churn-12345678'], fail
        try:
            with self.assertRaises(OSError):
                listing.role_delete('D', 'S', {'seed': 2})
        finally:
            listing.await_start, os.listdir, os.unlink = original

    def test_copy_source_stays_present(self):
        calls = []
        class Workers(object):
            def start(self, role, d, **arg):
                calls.append((role, arg.get('goes')))
                raise RuntimeError('stop before commands')
        checks = listing.Checks({'dir': 'D', 'files': 1, 'rounds': 1, 'listers': 1, 'one-handle': False})
        checks.scratch = lambda *args: ('D', [], [])
        original, listing.Others = listing.Others, Workers
        try:
            with self.assertRaises(RuntimeError):
                checks.commands()
        finally:
            listing.Others = original
        self.assertEqual(calls, [('list', False)])


class Outcomes(unittest.TestCase):
    def test_totals_cannot_hide_two_winners_and_two_losers(self):
        self.assertTrue(races.wrong('unlink-unlink', 2, {'ok': 1, 'ENOENT': 1}, {'ok': 1, 'ENOENT': 1}))
        self.assertTrue(races.wrong('unlink-unlink', 2, ['ok', 'ENOENT'], ['ok', 'ENOENT']))
        self.assertFalse(races.wrong('unlink-unlink', 2, ['ok', 'ENOENT'], ['ENOENT', 'ok']))

    def test_invalid_or_incomplete_rounds(self):
        self.assertTrue(races.wrong('unlink-unlink', 0, {}, {}))
        self.assertTrue(races.wrong('unknown-pair', 1, ['ok'], ['ok']))
        self.assertTrue(races.wrong('unlink-stat', 2, ['ok'], ['ok']))

    def test_specific_errors(self):
        for pair, error in [('unlink-create', 'ENOENT'), ('unlink-exclusive', 'ENOENT'),
                            ('unlink-access', 'EIO'), ('replace-stat', 'ENOENT')]:
            self.assertTrue(races.wrong(pair, 1, ['ok'], [error]))
        self.assertFalse(races.wrong('unlink-exclusive', 1, ['ok'], ['EEXIST']))
        self.assertFalse(races.wrong('rmdir-inside', 1, ['ENOTEMPTY'], ['ok']))
        self.assertTrue(races.wrong('rmdir-inside', 1, ['ENOTEMPTY'], ['ENOENT']))

    def test_access_propagates_io_failure(self):
        def fault(path, mode):
            races.ctypes.set_errno(errno.EIO)
            return -1
        original, races.access = races.access, fault
        try:
            with self.assertRaises(OSError) as caught:
                races.call('access', 'D', 'n')
        finally:
            races.access = original
        self.assertEqual(caught.exception.errno, errno.EIO)


if __name__ == '__main__':
    unittest.main()
