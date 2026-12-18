"""Linux regular-file boundary controls. No guest or disk device arguments."""
import os
import tempfile
import unittest

window = __import__('btrfs-window')


class WindowTest(unittest.TestCase):
    def setUp(self):
        self.base = tempfile.TemporaryFile()
        self.view = tempfile.TemporaryFile()
        self.out = tempfile.TemporaryFile()
        for stream in (self.base, self.view, self.out):
            self.addCleanup(stream.close)
        self.base.truncate(384 << 20)
        self.view.truncate(384 << 20)

    def extract(self):
        window.extract(self.base.fileno(), self.view.fileno(), self.out.fileno())

    def test_boundary_sectors(self):
        os.pwrite(self.view.fileno(), b'A' * 512, 1 << 20)
        os.pwrite(self.view.fileno(), b'B' * 512, (257 << 20) - 512)
        self.extract()
        self.assertEqual(os.fstat(self.out.fileno()).st_size, 256 << 20)
        self.assertEqual(os.pread(self.out.fileno(), 512, 0), b'A' * 512)
        self.assertEqual(os.pread(self.out.fileno(), 512, (256 << 20) - 512), b'B' * 512)
        with self.assertRaisesRegex(ValueError, 'nonzero'):
            window.check_blank(self.out.fileno())

    def test_outside(self):
        for offset in (0, (1 << 20) - 1, 257 << 20, (321 << 20) - 1, (384 << 20) - 1):
            os.pwrite(self.view.fileno(), b'X', offset)
            with self.assertRaisesRegex(ValueError, 'outside'):
                self.extract()
            self.assertEqual(os.fstat(self.out.fileno()).st_size, 0)
            os.pwrite(self.view.fileno(), b'\0', offset)

    def test_lengths(self):
        for size in ((384 << 20) - 1, (384 << 20) + 1):
            self.view.truncate(size)
            with self.assertRaisesRegex(ValueError, 'length'):
                self.extract()

    def test_not_fresh(self):
        self.out.truncate(1)
        with self.assertRaisesRegex(ValueError, 'fresh'):
            self.extract()

    def test_zero(self):
        self.extract()
        window.check_blank(self.out.fileno())


if __name__ == '__main__':
    unittest.main()
