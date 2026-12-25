import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from types import SimpleNamespace
import dot_portable_hybrid as portable
from test_dot_review_dataset import fixture, CANDIDATE

class PortableReviewTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup)
        self.root=Path(self.tmp.name)/'checkout';self.root.mkdir()
        self.file=Path(self.tmp.name)/'synthetic.json'
        self.file.write_text(json.dumps(fixture()))
        self.args=SimpleNamespace(review_dataset=self.file, candidate=CANDIDATE,
            sha256=hashlib.sha256(self.file.read_bytes()).hexdigest(),output=Path(self.tmp.name)/'result.json')
    def read(self,head=CANDIDATE,status=''):
        with patch.object(portable,'ROOT',self.root),patch.object(portable.subprocess,'check_output',side_effect=[head,status]):
            return portable.private_review(self.args)
    def test_exact_commit_clean_and_hash(self):
        self.assertEqual(self.read(),fixture())
        with self.assertRaisesRegex(RuntimeError,'clean checkout'):self.read(head='b'*40)
        with self.assertRaisesRegex(RuntimeError,'clean checkout'):self.read(status=' M file')
        self.args.sha256='b'*64
        with self.assertRaisesRegex(ValueError,'hash mismatch'):self.read()
    def test_source_and_output_outside_repository(self):
        self.args.output.write_text('existing')
        with self.assertRaisesRegex(RuntimeError,'new output'):self.read()
        self.args.output=self.root/'result.json'
        with self.assertRaisesRegex(RuntimeError,'outside'):self.read()
        self.args.output=None
        self.args.review_dataset=self.root/'data.json'
        with self.assertRaisesRegex(RuntimeError,'dataset belongs outside'):self.read()
    def test_conflicting_modes_refused(self):
        for args in (['--review-dataset',str(self.file),'--trace-stages'],['--output','foo'],['--validate-only']):
            with patch('sys.argv',['probe']+args),patch('sys.stderr'):
                with self.assertRaises(SystemExit):portable.parse_args()

if __name__=='__main__':unittest.main()
