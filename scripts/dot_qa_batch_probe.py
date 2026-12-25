#!/usr/bin/env python3
"""Check real padded-batch equivalence against the frozen scalar QA probe."""
import argparse
import json
from pathlib import Path
import time
import onnxruntime as ort
from tokenizers import Tokenizer
from dot_extractive_qa import ROOT, PINS, HISTORICAL, PAIR_FILE, MODEL, REVISION, check, evaluate_batch


def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--weights',type=Path,required=True);p.add_argument('--output',type=Path,required=True);args=p.parse_args()
    if args.output.exists():raise ValueError('new output required')
    for name,pin in PINS.items():check(args.weights/name,pin)
    corpus=ROOT/'docs/M3.3_MEMORY_BLIND.json';pairs=ROOT/'docs/DOT_HISTORICAL_PAIR_ADJUDICATION.json';check(corpus,HISTORICAL);check(pairs,PAIR_FILE)
    data=json.loads(corpus.read_text());old=json.loads((ROOT/'docs/DOT_EXTRACTIVE_QA.json').read_text())
    if old['model']!=MODEL or old['revision']!=REVISION or old['pins']!=PINS or old['pairs_sha256']!=PAIR_FILE or not old['complete'] or len(old['rows'])!=32:raise ValueError('wrong scalar comparison')
    tok=Tokenizer.from_file(str(args.weights/'tokenizer.json'));tok.no_truncation();tok.no_padding()
    opts=ort.SessionOptions();opts.intra_op_num_threads=4;opts.inter_op_num_threads=1
    start=time.monotonic();session=ort.InferenceSession(str(args.weights/'model.onnx'),sess_options=opts,providers=['CPUExecutionProvider']);load=time.monotonic()-start
    rows=[];start=time.monotonic()
    for offset in range(0,len(old['rows']),8):
        group=old['rows'][offset:offset+8];queries=[(data['cases'][r['i']]['q'],data['facts'][r['row']]) for r in group]
        results=evaluate_batch(queries,tok,session)
        for a,b in zip(group,results):
            rows.append({'i':a['i'],'row':a['row'],'scalar_margin':a['margin'],'batch_margin':b['margin'],
                         'span_equal':a['span']==b['span'] and a['offsets']==b['offsets'],
                         'decision_equal':all((a['margin']>t)==(b['margin']>t) for t in (0,2.2))})
    elapsed=time.monotonic()-start
    report={'model':MODEL,'revision':REVISION,'load_seconds':load,'scalar_seconds':sum(r['seconds'] for r in old['rows']),
            'batch_seconds':elapsed,'pairs':len(rows),'max_margin_difference':max(abs(r['scalar_margin']-r['batch_margin']) for r in rows),
            'equal_spans':sum(r['span_equal'] for r in rows),'equal_decisions':sum(r['decision_equal'] for r in rows),'rows':rows}
    with args.output.open('x') as out:json.dump(report,out,ensure_ascii=False,indent=2)
    print(json.dumps({k:v for k,v in report.items() if k!='rows'},indent=2))

if __name__=='__main__':main()
