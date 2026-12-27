# platform: host-agnostic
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
        good = {'threads': [4, 3], 'bad': 0}
        changes = {'delete': 50, 'create': 100, 'rename': 50}
        said = {'list': [good, good], 'churn': [changes, changes]}
        self.assertFalse(listing.worker_error(said, 2, 2, 2))
        self.assertTrue(listing.worker_error(said, 3, 2, 2))
        said['list'][1] = dict(good, threads=[100, 1])
        self.assertTrue(listing.worker_error(said, 2, 2, 2))
        said['list'][1] = good
        said['churn'][1] = dict(changes, rename=1)
        self.assertTrue(listing.worker_error(said, 2, 2, 2))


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
