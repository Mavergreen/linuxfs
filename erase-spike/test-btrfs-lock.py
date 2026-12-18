"""Synthetic receipts. No device access."""
import hashlib
import unittest
from unittest.mock import patch

stub = __import__('check-btrfs-stub')
digest = hashlib.sha256()
for _ in range(524208 // 16):
    digest.update(bytes(8192))
log = 'before identity disk1 0x123\nafter identity disk1 0x123 0xabc\n'
receipt = 'locked-blank 123-1 /dev/rdisk1s1 0x123 0xabc 20480 268394496 0 -1 -1 ' + digest.hexdigest()


@patch.object(stub.argv_check, 'check', return_value=('disk1s1', 40, 524208))
class Admission(unittest.TestCase):
    def test_pass(self, argv):
        self.assertEqual(stub.check('123-1', '', log, receipt)[0], 'disk1s1')

    def test_populated(self, argv):
        data=bytearray(stub.LENGTH)
        data[65536]=1
        data[-1]=2
        msg=receipt.replace('locked-blank','locked-content').replace(
            '0 -1 -1 '+digest.hexdigest(),
            '2 65536 268394495 '+hashlib.sha256(data).hexdigest())
        self.assertEqual(stub.check('123-1','',log,msg,data)[1],2)
        data[-1]=0
        with self.assertRaises(ValueError):
            stub.check('123-1','',log,msg,data)

    def test_refuse(self, argv):
        for bad in [receipt.replace('locked-blank', 'slice-observation'),
                    receipt + '\n' + receipt, receipt + '\nobserver failed',
                    receipt.replace('123-1', '123-2'), receipt.replace('0xabc', '0x456'),
                    receipt.replace('268394496', '268435456'),
                    receipt.replace('0 -1 -1', '1 0 0').replace(digest.hexdigest(), 'a'*64),
                    receipt.replace(digest.hexdigest(), 'a'*64)]:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                stub.check('123-1', '', log, bad)


if __name__ == '__main__':
    unittest.main()
