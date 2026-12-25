#!/usr/bin/env python3
"""Opened synthetic diagnostic: extractive question answering with no-answer head.
Uses a pinned public ONNX model, CPU only, no network, no actual personal data.
An exact answer substring and no-answer logit margin are not entailment.
"""
import argparse
import hashlib
import json
from pathlib import Path
import time
import numpy as np
import onnxruntime as ort
from tokenizers import Tokenizer

ROOT=Path(__file__).resolve().parents[1]
MODEL='onnx-community/xlm-roberta-base-squad2-distilled-ONNX'
REVISION='484112fae76dde6ad01b640192d559cbc2d488e1'
PINS={'model.onnx':'41f21d9666108367128405c23429b3654f5e61a748c3e5fa6754d05cb13e1fc6',
      'tokenizer.json':'3a56def25aa40facc030ea8b0b87f3688e4b3c39eb8b45d5702b3a1300fe2a20'}
HISTORICAL='4fab38fbd3e1baad0663f55d30273f87737e16b49dbea51c2f686efa9ddcbe4b'
PAIR_FILE='5298fd09dab89117f1ab6e821b5122b9af171c7301e0918498245a138abcd520'

def check(path,expected):
    with path.open('rb') as f:actual=hashlib.file_digest(f,'sha256').hexdigest()
    if actual!=expected:raise ValueError(f'wrong content digest: {path.name}')


def span_from_logits(record,encoded,start,end):
    n=len(encoded.ids)
    if n>512:raise ValueError('input too long; no silent truncation')
    context=[i for i,sid in enumerate(encoded.sequence_ids) if sid==1 and encoded.offsets[i][1]>encoded.offsets[i][0]]
    if not context or encoded.sequence_ids[0] is not None:raise ValueError('invalid tokenizer pair segmentation')
    if start.shape!=(n,) or end.shape!=start.shape or not np.isfinite(start).all() or not np.isfinite(end).all():
        raise ValueError('invalid logits')
    null=float(start[0]+end[0])
    # Only contiguous literal context spans with at most 24 tokens. CLS is
    # the SQuAD2 no-answer position; difference is a heuristic logit margin,
    # not a calibrated probability. Never choose question/special tokens.
    candidates=[(float(start[i]+end[j]),i,j) for i in context for j in context if i<=j<i+24]
    score,i,j=max(candidates)
    a,b=encoded.offsets[i][0],encoded.offsets[j][1]
    if not 0<=a<b<=len(record):raise ValueError('bad source offsets')
    return {'span':record[a:b],'offsets':[a,b],'null_logit':null,'span_logit':score,'margin':score-null}


def evaluate_span(question,record,tok,session):
    encoded=tok.encode(question,record)
    if len(encoded.ids)>512:raise ValueError('input too long; no silent truncation')
    inputs={'input_ids':np.array([encoded.ids],dtype=np.int64),
            'attention_mask':np.array([encoded.attention_mask],dtype=np.int64),
            'token_type_ids':np.array([encoded.type_ids],dtype=np.int64)}
    names=[i.name for i in session.get_inputs()]
    if not set(names).issubset(inputs) or 'input_ids' not in names:raise ValueError('unexpected model inputs')
    start,end=session.run(['start_logits','end_logits'],{k:inputs[k] for k in names})
    if start.shape!=(1,len(encoded.ids)) or end.shape!=start.shape:raise ValueError('invalid logits')
    return span_from_logits(record,encoded,start[0],end[0])


def evaluate_batch(pairs,tok,session):
    # Bound batch memory. Explicit right-padding preserves original offsets;
    # attention zero and slicing exclude all padding from possible answers.
    if not 1<=len(pairs)<=8:raise ValueError('batch size outside bound')
    pad=tok.token_to_id('<pad>')
    if pad!=1:raise ValueError('unexpected pad token')
    enc=tok.encode_batch(pairs);width=max(len(e.ids) for e in enc)
    if width>512:raise ValueError('input too long; no silent truncation')
    inputs={k:np.array([getattr(e,attr)+[fill]*(width-len(e.ids)) for e in enc],dtype=np.int64)
            for k,attr,fill in [('input_ids','ids',pad),('attention_mask','attention_mask',0),('token_type_ids','type_ids',0)]}
    names=[i.name for i in session.get_inputs()]
    if not set(names).issubset(inputs) or 'input_ids' not in names or 'attention_mask' not in names:raise ValueError('unexpected model inputs')
    start,end=session.run(['start_logits','end_logits'],{k:inputs[k] for k in names})
    if start.shape!=(len(pairs),width) or end.shape!=start.shape:raise ValueError('invalid logits')
    return [span_from_logits(record,e,start[i,:len(e.ids)],end[i,:len(e.ids)]) for i,((_,record),e) in enumerate(zip(pairs,enc))]


def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--weights',type=Path,required=True);p.add_argument('--output',type=Path,required=True)
    args=p.parse_args()
    if args.output.exists():raise ValueError('new output required')
    for name,pin in PINS.items():check(args.weights/name,pin)
    corpus=ROOT/'docs/M3.3_MEMORY_BLIND.json';pairs=ROOT/'docs/DOT_HISTORICAL_PAIR_ADJUDICATION.json'
    check(corpus,HISTORICAL);check(pairs,PAIR_FILE)
    data=json.loads(corpus.read_text());pair_data=json.loads(pairs.read_text())
    if not pair_data['complete']:raise ValueError('incomplete pair fixture')
    keys=[(r['i'],r['row']) for block in pair_data['blocks'] for r in block['rows']]
    if len(keys)!=32 or len(set(keys))!=32:raise ValueError('pair fixture shape')
    tok=Tokenizer.from_file(str(args.weights/'tokenizer.json'))
    tok.no_truncation();tok.no_padding()
    opts=ort.SessionOptions();opts.intra_op_num_threads=4;opts.inter_op_num_threads=1
    start=time.monotonic();session=ort.InferenceSession(str(args.weights/'model.onnx'),sess_options=opts,providers=['CPUExecutionProvider']);load=time.monotonic()-start
    rows=[]
    for i,j in keys:
        start=time.monotonic(); prediction=evaluate_span(data['cases'][i]['q'],data['facts'][j],tok,session)
        rows.append({'i':i,'row':j,'seconds':time.monotonic()-start,**prediction})
        print('PAIR',len(rows),'/',len(keys),flush=True)
    # Label scoring is separate, once all 32 predictions are complete.
    scores={}
    for threshold in (0.0,2.2):
        tp=fp=0
        for row in rows:
            if row['margin']<=threshold:continue
            if row['row'] in data['cases'][row['i']]['ids']:tp+=1
            else:fp+=1
        scores[str(threshold)]={'tp':tp,'fp':fp,'positive':sum(j in data['cases'][i]['ids'] for i,j in keys),'negative':sum(j not in data['cases'][i]['ids'] for i,j in keys),
                               'precision':tp/(tp+fp) if tp+fp else None,'recall':tp/sum(j in data['cases'][i]['ids'] for i,j in keys)}
    report={'model':MODEL,'revision':REVISION,'pins':PINS,'runtime':ort.__version__,'fixture_sha256':HISTORICAL,'pairs_sha256':PAIR_FILE,
            'load_seconds':load,'complete':True,'metrics_by_margin':scores,'rows':rows}
    with args.output.open('x') as out:json.dump(report,out,ensure_ascii=False,indent=2)
    print(json.dumps({k:v for k,v in report.items() if k!='rows'},indent=2))

if __name__=='__main__':main()
