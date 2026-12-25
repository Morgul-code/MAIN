import copy
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import dot_pair_verifier as verifier


class ResumeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.output = Path(self.tmp.name)/'result.json'
        self.complete = json.loads((verifier.ROOT/'docs/DOT_HISTORICAL_PAIR_ADJUDICATION.json').read_text())
        self.checkpoint=copy.deepcopy(self.complete)
        self.checkpoint['blocks']=self.checkpoint['blocks'][:1]
        self.checkpoint['complete']=False
        self.checkpoint.pop('supported_metrics',None)
        self.checkpoint.pop('quote_matched_metrics',None)
        self.calls=0

    def run_probe(self,checkpoint,resume=True):
        self.output.write_text(json.dumps(checkpoint))
        args=['probe','--native',str(verifier.ROOT/'docs/DOT_NATIVE_043D_HISTORY_PREDICTIONS.json'),
              '--proposals',str(verifier.ROOT/'docs/DOT_HISTORICAL_MODEL_PROPOSALS.json'),
              '--output',str(self.output)]
        if resume:args.append('--resume')
        def request(path,data=None,timeout=None):
            if path=='version': return {'version':'0.40.25'}
            if path=='tags': return {'models':[{'name':verifier.MODEL,'digest':verifier.DIGEST}]}
            assert path=='chat'
            self.calls+=1
            n=data['format']['properties']['verdicts']['minItems']
            return {'done':True,'done_reason':'stop','message':{'content':json.dumps({'verdicts':[{'supported':False,'quote':''} for _ in range(n)]})}}
        with patch('sys.argv',args),patch.object(verifier,'request',request),patch('builtins.print'):
            verifier.main()
        return json.loads(self.output.read_text())

    def test_resume_only_unattempted(self):
        output=self.run_probe(self.checkpoint)
        self.assertEqual(self.calls,5)
        self.assertEqual(output['blocks'][0],self.checkpoint['blocks'][0])
        self.assertTrue(output['complete'])
        self.assertEqual(len(output['blocks']),6)

    def test_reject_changed_checkpoint(self):
        self.checkpoint['digest']='0'*64
        with self.assertRaisesRegex(ValueError,'identity mismatch'):self.run_probe(self.checkpoint)
        self.assertEqual(self.calls,0)

    def test_reject_complete_or_existing_checkpoint(self):
        with self.assertRaisesRegex(ValueError,'already attempted'):self.run_probe(self.complete)
        with self.assertRaisesRegex(ValueError,'new output file'):self.run_probe(self.checkpoint,resume=False)
        self.assertEqual(self.calls,0)

    def test_reject_changed_quote_or_id(self):
        row=self.checkpoint['blocks'][0]['rows'][0]
        row['row']=-1
        with self.assertRaisesRegex(ValueError,'row mismatch'):self.run_probe(self.checkpoint)
        self.assertEqual(self.calls,0)

if __name__=='__main__':unittest.main()
