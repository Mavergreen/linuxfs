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
        original, ready = listing.whole, listing.ready
        def crashed(*args):
            raise RuntimeError('crashed reader')
        listing.whole, listing.ready = crashed, lambda path: None
        try:
            result = listing.role_list(os.path.dirname(__file__), __file__,
                                       dict(one=False, k=0, keep=os.listdir(os.path.dirname(__file__)), threads=2))
        finally:
            listing.whole, listing.ready = original, ready
        self.assertIn('crashed reader', str(result))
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


if __name__ == '__main__':
    unittest.main()
