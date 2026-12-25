import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import dot_model_review_author as author
from test_dot_review_dataset import fixture,CANDIDATE

class AuthorTests(unittest.TestCase):
    def test_format_and_failure_checkpoint(self):
        data=fixture()
        for fail in (False,True):
            with tempfile.TemporaryDirectory() as name:
                output=Path(name)/'synthetic.json';calls=[]
                def request(path):
                    return {'version':'0.40.25'} if path=='version' else {'models':[{'name':author.MODEL,'digest':author.DIGEST}]}
                def call(prompt,schema,max_tokens,seed):
                    calls.append(prompt)
                    if len(calls)==1:return {'facts':data['facts']},1.0
                    group=author.GROUPS[len(calls)-2][0]
                    if fail:raise ValueError('model incomplete')
                    return {'cases':[{'q':c['q'],'ids':c['ids']} for c in data['cases'] if c['group']==group]},1.0
                with patch('sys.argv',['author','--candidate',CANDIDATE,'--output',str(output)]),patch.object(author,'request',request),patch.object(author,'call',call),patch('builtins.print'):
                    if fail:
                        with self.assertRaisesRegex(ValueError,'model incomplete'):author.main()
                        self.assertFalse(output.exists())
                        partial=json.loads(output.with_name(output.name+'.partial').read_text());self.assertEqual(partial['attempting'],'single')
                    else:
                        author.main();result=json.loads(output.read_text());self.assertEqual(result['facts'],data['facts']);self.assertEqual(result['cases'],data['cases'])
                        self.assertNotIn('legacy',calls[0]);self.assertEqual(len(calls),5)

if __name__=='__main__':unittest.main()
