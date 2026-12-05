import unittest
from service import read_item

class Access(unittest.TestCase):
    def test_owner(self):
        self.assertEqual(read_item({'tenant':'north','role':'reader'}, 'a')['value'], 'sample-a')
    def test_anonymous(self):
        self.assertIsNone(read_item(None,'a'))
    def test_other_tenant(self):
        self.assertIsNone(read_item({'tenant':'south','role':'reader'},'a'))
    def test_wrong_role(self):
        self.assertIsNone(read_item({'tenant':'north','role':'guest'},'a'))
    def test_missing_tenant(self):
        self.assertIsNone(read_item({'role':'reader'},'a'))
    def test_missing_item(self):
        self.assertIsNone(read_item({'tenant':'north','role':'reader'},'missing'))
