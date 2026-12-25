#!/usr/bin/env python3
"""Opened retrospective QA reranking of actual c078 wide candidate IDs.
Frozen query-only pool; never restore role-gated queries, never deploy.
Reports candidate coverage separately from any four-row answer metrics.
"""
import argparse
import json
from pathlib import Path
import time
import os
import math
import onnxruntime as ort
from tokenizers import Tokenizer
from dot_extractive_qa import ROOT, PINS, MODEL, REVISION, HISTORICAL, check, evaluate_span
from dot_score_retrieval import score

POOL_SHA='ea3a8ea711853d3ad95aad944b38e23e30352ad2fd6ad3bb631e163bfa496e2e'

def coverage(data,rows):
    n=len(rows);assert n==len(data['cases'])
    wanted=sum(len(c['ids']) for c in data['cases'])
    relevant=sum(len(set(c['ids'])&set(row)) for c,row in zip(data['cases'],rows));returned=sum(len(set(row)) for row in rows)
    empty=sum(not set(row) and not c['ids'] for c,row in zip(data['cases'],rows))
    negatives=sum(not c['ids'] for c in data['cases'])
    return {'relevant':relevant,'expected':wanted,'returned':returned,'false':returned-relevant,
            'recall':relevant/wanted,'precision':relevant/returned if returned else 0,'correct_empty':empty,'empty_total':negatives}

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--weights',type=Path,required=True);p.add_argument('--output',type=Path,required=True);p.add_argument('--resume',action='store_true');args=p.parse_args()
    if args.output.exists() and not args.resume:raise ValueError('new output required')
    for name,pin in PINS.items():check(args.weights/name,pin)
    historical=ROOT/'docs/M3.3_MEMORY_BLIND.json';pool=ROOT/'docs/DOT_WIDE_CANDIDATES_C078.json'
    check(historical,HISTORICAL);check(pool,POOL_SHA)
    data=json.loads(historical.read_text());wide=json.loads(pool.read_text())['rows']
    assert [r['i'] for r in wide]==list(range(len(data['cases'])))
    for row in wide:
        for name in ('candidate_ids','final_ids'):
            ids=row[name];assert type(ids) is list and len(ids)==len(set(ids)) and all(type(i) is int and 0<=i<len(data['facts']) for i in ids)
        if row['gated']:assert not row['candidate_ids'] and not row['final_ids']
    header={'mode':'opened candidate-only; not deployed or independent','model':MODEL,'revision':REVISION,'pins':PINS,
            'pool_sha256':POOL_SHA,'fixture_sha256':HISTORICAL,'pairs':sum(len(r['candidate_ids']) for r in wide)}
    rows=[]; previous_seconds=0.0
    if args.resume:
        partial=json.loads(args.output.read_text())
        if partial.get('complete') or any(partial.get(k)!=v for k,v in header.items()):raise ValueError('checkpoint already finished or mismatched')
        rows=partial['rows'];previous_seconds=partial['seconds']
        if not 0<len(rows)<=len(wide) or not math.isfinite(previous_seconds) or previous_seconds<0:raise ValueError('invalid checkpoint')
        for index,row in enumerate(rows):
            item=wide[index];pool_ids=set(item['candidate_ids'])
            if row['i']!=index or row['gated']!=item['gated'] or len(row['margins_in_pool_order'])!=len(pool_ids) or not all(math.isfinite(x) for x in row['margins_in_pool_order']):raise ValueError('invalid checkpoint row')
            for k,limit in [('margin0_top4',4),('margin22_top4',4),('margin0_top8',8),('top8_unthresholded',8)]:
                ids=row[k]
                if len(ids)>limit or len(set(ids))!=len(ids) or not set(ids).issubset(pool_ids):raise ValueError('invalid checkpoint shortlist')
            if set(row['native_plus_margin0_top4'])!=set(item['final_ids'])|set(row['margin0_top4']) or set(row['native_plus_top8'])!=set(item['final_ids'])|set(row['top8_unthresholded']):raise ValueError('invalid checkpoint union')
    tokenizer=Tokenizer.from_file(str(args.weights/'tokenizer.json'));tokenizer.no_truncation();tokenizer.no_padding()
    opts=ort.SessionOptions();opts.intra_op_num_threads=4;opts.inter_op_num_threads=1
    start=time.monotonic();session=ort.InferenceSession(str(args.weights/'model.onnx'),sess_options=opts,providers=['CPUExecutionProvider']);load=time.monotonic()-start
    start=time.monotonic()
    def save(report):
        tmp=args.output.with_name(args.output.name+'.tmp');tmp.write_text(json.dumps(report,ensure_ascii=False,separators=(',',':')));os.replace(tmp,args.output)
    for item in wide[len(rows):]:
        i=item['i'];q=data['cases'][i]['q'];predictions=[]
        for j in item['candidate_ids']:
            result=evaluate_span(q,data['facts'][j],tokenizer,session);predictions.append((result['margin'],j))
        ranked=sorted(predictions,key=lambda x:(-x[0],x[1]));top0=[j for margin,j in ranked if margin>0];top22=[j for margin,j in ranked if margin>2.2]
        # Fixed shortlist sizes and thresholds, no retrospective tuning.
        rows.append({'i':i,'gated':item['gated'], 'margin0_top4':top0[:4], 'margin22_top4':top22[:4],
                     'margin0_top8':top0[:8], 'top8_unthresholded':[j for _,j in ranked[:8]],
                     'native_plus_margin0_top4':sorted(set(item['final_ids'])|set(top0[:4])),
                     'native_plus_top8':sorted(set(item['final_ids'])|set(j for _,j in ranked[:8])),
                     'margins_in_pool_order':[round(margin,6) for margin,_ in predictions]})
        save({**header,'load_seconds':load,'seconds':previous_seconds+time.monotonic()-start,'complete':False,'rows':rows})
        if (i+1)%10==0 or i+1==len(wide):print('QUERY',i+1,'/',len(wide),'seconds',round(previous_seconds+time.monotonic()-start,1),flush=True)
    metrics={}
    for key in ('margin0_top4','margin22_top4','margin0_top8','top8_unthresholded','native_plus_margin0_top4','native_plus_top8'):
        result=coverage(data,[r[key] for r in rows])
        if key in ('margin0_top4','margin22_top4'):
            result['four_row_diagnostic']=score(data,'\n'.join(f'QA {i} 0 0 {json.dumps(r[key])}' for i,r in enumerate(rows)),'QA')
        metrics[key]=result
    report={**header,'load_seconds':load,'seconds':previous_seconds+time.monotonic()-start,'complete':True,'metrics':metrics,'rows':rows}
    save(report)
    print(json.dumps({k:v for k,v in report.items() if k!='rows'},indent=2))

if __name__=='__main__':main()
