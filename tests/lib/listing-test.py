# platform: host-agnostic
from __future__ import print_function
import errno, os, sys, unittest
import listing, races


class Guards(unittest.TestCase):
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


if __name__ == '__main__':
    unittest.main()
