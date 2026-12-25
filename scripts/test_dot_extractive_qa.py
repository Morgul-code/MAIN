import unittest
from types import SimpleNamespace
try:
    import numpy as np
    import dot_extractive_qa as qa
except ModuleNotFoundError as exc:
    if exc.name not in {"numpy", "onnxruntime", "tokenizers"}: raise
    raise unittest.SkipTest("Optional offline QA runtime is not installed")

class FakeTokenizer:
    def encode(self,q,r):
        return SimpleNamespace(ids=[0,5,2,7,9,2],attention_mask=[1]*6,type_ids=[0]*6,
            sequence_ids=[None,0,None,1,1,None],offsets=[(0,0),(0,1),(0,0),(0,6),(7,11),(0,0)])
class FakeSession:
    def __init__(self,start,end): self.start,self.end=start,end
    def get_inputs(self):return [SimpleNamespace(name='input_ids'),SimpleNamespace(name='attention_mask')]
    def run(self,outputs,inputs):
        assert outputs==['start_logits','end_logits'] and set(inputs)=={'input_ids','attention_mask'}
        return [np.array([self.start]),np.array([self.end])]

class SpanTests(unittest.TestCase):
    def test_select_context_not_question_and_literal_offsets(self):
        result=qa.evaluate_span('Q','фонарь дома',FakeTokenizer(),FakeSession([0,999,0,9,1,999],[0,999,0,2,8,999]))
        self.assertEqual(result['span'],'фонарь дома')
        self.assertEqual(result['offsets'],[0,11])
        self.assertEqual(result['margin'],17)
    def test_null_can_beat_best_context(self):
        result=qa.evaluate_span('Q','фонарь дома',FakeTokenizer(),FakeSession([9,999,0,1,2,999],[9,999,0,2,3,999]))
        self.assertLess(result['margin'],0)
        self.assertEqual(result['span'],'дома')
    def test_padding_is_not_candidate_span(self):
        class Tok(FakeTokenizer):
            def token_to_id(self,token):return 1 if token=='<pad>' else None
            def encode_batch(self,pairs):
                x=self.encode(*pairs[0]);y=self.encode(*pairs[1])
                y.ids=y.ids[:-2]+[2];y.attention_mask=[1]*5;y.type_ids=[0]*5
                y.sequence_ids=[None,0,None,1,None];y.offsets=y.offsets[:4]+[(0,0)]
                return [x,y]
        class Session(FakeSession):
            def run(self,outputs,inputs):
                np.testing.assert_equal(inputs['attention_mask'],[[1]*6,[1]*5+[0]])
                np.testing.assert_equal(inputs['input_ids'][1,-1],1)
                return [np.array([[0,99,0,9,1,99],[0,99,0,8,99,999]]),np.array([[0,99,0,2,8,99],[0,99,0,8,99,999]])]
        out=qa.evaluate_batch([('Q','фонарь дома'),('Q','фонарь')],Tok(),Session([],[]))
        self.assertEqual([r['span'] for r in out],['фонарь дома','фонарь'])
        with self.assertRaisesRegex(ValueError,'batch size'):qa.evaluate_batch([],Tok(),Session([],[]))

    def test_bad_output_rejected(self):
        with self.assertRaisesRegex(ValueError,'invalid logits'):
            qa.evaluate_span('Q','фонарь дома',FakeTokenizer(),FakeSession([0]*3,[0]*3))

if __name__=='__main__':unittest.main()
