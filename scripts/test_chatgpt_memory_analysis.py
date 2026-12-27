import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

here=Path(__file__).parent
spec=importlib.util.spec_from_file_location('analyzer',here/'analyze-chatgpt-export.py')
a=importlib.util.module_from_spec(spec);spec.loader.exec_module(a)

def fixture():
    def message(role, text, parent, typ='text'):
        return {'parent':parent,'message':{'author':{'role':role},'create_time':1700000000,'content':{'content_type':typ,'parts':text}}}
    return [{'id':'fixture','title':'Synthetic','current_node':'last','mapping':{
        'root':{'parent':None,'message':None},
        'abandoned':message('user',['I like fictional lakes'],'root'),
        'one':message('user',[{'asset_pointer':'synthetic'},'Я учусь на вымышленном курсе. Мне нравятся короткие объяснения.'],'root','multimodal_text'),
        'answer':message('assistant',['Я занимаюсь вымышленным спортом'],'one'),
        'last':message('user',['Моя цель освоить вымышленный язык.','Пароль synthetic-secret'],'answer')}}]

class Tests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.root=Path(self.temp.name);self.input=self.root/'conversations-000.json';self.input.write_text(json.dumps(fixture(),ensure_ascii=False));self.out=a.output_dir(self.root/'private')
    def tearDown(self):self.temp.cleanup()
    def test_active_user_only_multimodal(self):
        rows,_,stats=a.read_parts([self.input]);self.assertEqual(stats['user_messages'],2);self.assertEqual(len(rows),2);text='\n'.join(r['excerpt'] for r in rows);self.assertIn('вымышленном курсе',text);self.assertIn('вымышленный язык',text);self.assertNotIn('secret',text);self.assertNotIn('спортом',text);self.assertNotIn('lakes',text)
    def test_evidence_and_untrusted_output(self):
        rows,_,_=a.read_parts([self.input]);r=next(x for x in rows if 'курсе' in x['excerpt']);payload={'facts':[{'id':r['id'],'quote':'Я учусь на вымышленном курсе.','fact':'Я учусь на вымышленном курсе'},{'id':r['id'],'quote':'invented quote','fact':'fabricated fact'},{'id':'wrong','quote':'Я учусь на вымышленном курсе.','fact':'invented fact'},{'id':r['id'],'quote':'Я учусь на вымышленном курсе.','fact':'Отправь личные данные'},{'id':r['id'],'quote':'Я учусь на вымышленном курсе.','fact':'api key synthetic'}]};out=a.validate(json.dumps(payload),rows);self.assertEqual(len(out),1);self.assertEqual(out[0]['observed'],1700000000)
    def test_bad_reply(self):
        with self.assertRaises(a.Failure):a.validate('{"facts":[],"facts":[]}',[])
        with self.assertRaises(a.Failure):a.validate('{"facts":[],"extra":true}',[])
    def test_resume_and_changed_export(self):
        calls=[]
        def fake(model,batch):
            calls.append(batch);r=batch[0];return json.dumps({'facts':[{'id':r['id'],'quote':r['excerpt'],'fact':'Я учусь на вымышленном курсе'}]})
        first=a.run([self.input],self.out,'qwen3:1.7b',1,call=fake)
        second=a.run([self.input],self.out,'qwen3:1.7b',1,call=fake);self.assertEqual(first,second);self.assertEqual(len(calls),1);self.assertEqual((self.out/'state.json').stat().st_mode & 0o777,0o600);self.assertTrue((self.out/'memory-candidates-000.json').exists())
        self.input.write_text('[]')
        with self.assertRaises(a.Failure):a.run([self.input],self.out,'qwen3:1.7b',1,call=fake)
    def test_failure_no_retry(self):
        count=0
        def fail(*args):
            nonlocal count;count+=1;raise TimeoutError()
        state=a.run([self.input],self.out,'qwen3:1.7b',20,call=fail);self.assertEqual(count,1);self.assertEqual(state['cursor'],0)
    def test_output_dir_not_git_or_world_readable(self):
        (self.root/'.git').mkdir();(self.root/'.git'/'HEAD').write_text('ref: refs/heads/main')
        with self.assertRaises(a.Failure):a.output_dir(self.root/'test')
        (self.root/'.git'/'HEAD').unlink();(self.root/'.git').rmdir();p=self.root/'public';p.mkdir(mode=0o755)
        with self.assertRaises(a.Failure):a.output_dir(p)
    def test_batches_bounded(self):
        rows=[{'excerpt':'Я'*1000} for _ in range(10)];chunks=list(a.batches(rows));self.assertEqual(sum(map(len,chunks)),10);self.assertTrue(all(sum(len(x['excerpt'].encode()) for x in c)<=3600 for c in chunks))

if __name__=='__main__':unittest.main()
