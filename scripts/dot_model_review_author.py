#!/usr/bin/env python3
"""Create a fresh synthetic corpus using a separate pinned local model author.
No code, prior datasets, metrics, or labels are given to the model. The
result is model-authored and requires independent label review; not a
human-certified benchmark. Save new private files outside the checkout.
No actual personal data, no cloud, no paid requests, no automatic retries.
"""
import argparse
import hashlib
import json
from pathlib import Path
import os
import re
import time
from dot_compact_verifier import ROOT, MODEL, DIGEST, request
from dot_review_dataset import validate

SYSTEM="""Ты автор вымышленного учебного набора поиска памяти на русском. Всё придумай, не используй данные реальных людей. Задачи должны быть естественными и разными, проверяемыми только по данным записям. Владельцем записей является рассказчик от первого лица; вопросы тоже от первого лица, не обращение к ассистенту. Не давай ответ, которого нельзя обосновать текстом. Отличай человека, предмет, действие, время, свойства, планы и отрицание. Не выдумывай причин или значения. Соблюдай ровно формат JSON, без пояснений."""
GROUPS=(('single',12,1,1),('compound',8,2,4),('missing',10,0,0),('unseen',10,0,0))

def call(prompt,schema,max_tokens,seed):
    start=time.monotonic()
    r=request('chat',{'model':MODEL,'stream':False,'think':False,'format':schema,
        'messages':[{'role':'system','content':SYSTEM},{'role':'user','content':prompt}],
        'options':{'temperature':0.55,'seed':seed,'num_ctx':4096,'num_predict':max_tokens}},timeout=240)
    if r.get('done') is not True or r.get('done_reason')!='stop':raise ValueError('incomplete author output')
    return json.loads(r['message']['content']),time.monotonic()-start

def main():
    args=argparse.ArgumentParser(description=__doc__);args.add_argument('--candidate',required=True);args.add_argument('--output',type=Path,required=True);args.add_argument('--resume',action='store_true');a=args.parse_args()
    if not re.fullmatch('[a-f0-9]{40}',a.candidate):raise ValueError('frozen candidate SHA required')
    file=a.output.resolve();checkpoint=file.with_name(file.name+'.partial')
    if file.exists() or file.is_relative_to(ROOT.resolve()) or (checkpoint.exists() and not a.resume):raise ValueError('new private file outside checkout required')
    os.umask(0o077)
    if request('version')['version']!='0.40.25':raise ValueError('wrong runtime')
    tags=[m for m in request('tags')['models'] if m['name']==MODEL]
    if len(tags)!=1 or tags[0]['digest']!=DIGEST:raise ValueError('model digest mismatch')
    header={'candidate':a.candidate,'model':MODEL,'digest':DIGEST,'prompt_version':1}
    state={**header,'facts':[],'blocks':[],'attempting':None}
    def save():
        tmp=checkpoint.with_name(checkpoint.name+'.tmp');tmp.write_text(json.dumps(state,ensure_ascii=False,indent=2));os.replace(tmp,checkpoint)
    if a.resume:
        state=json.loads(checkpoint.read_text())
        if any(state.get(k)!=v for k,v in header.items()) or state.get('attempting') is not None or len(state['facts'])!=30 or len(state['blocks'])>len(GROUPS):raise ValueError('invalid or unfinished author checkpoint; do not retry an attempted group')
        for block,group in zip(state['blocks'],GROUPS):
            if block['group']!=group[0] or len(block['cases'])!=group[1]:raise ValueError('checkpoint group mismatch')
    else:
        schema={'type':'object','additionalProperties':False,'required':['facts'],'properties':{'facts':{'type':'array','minItems':30,'maxItems':30,'uniqueItems':True,'items':{'type':'string','maxLength':180}}}}
        prompt="Придумай ровно 30 разных коротких записей о жизни вымышленного владельца. Разные темы: учёба, работа, хобби, предметы, путешествия, отношения, распорядок, покупка. Одно конкретное утверждение в каждой записи. В нескольких записях есть похожие предметы, разные люди, собственное намерение вместо действия, точное время или место, отрицание. Также создай несколько явно связанных пар записей (одна идентифицирует предмет, другая говорит о его свойстве), но не используй шаблонные порядковые номера в самих текстах. Только JSON: facts массив строк."
        state['attempting']='facts';save()
        out,secs=call(prompt,schema,1500,20261225)
        f=out.get('facts')
        if type(f) is not list or len(f)!=30 or not all(type(x) is str and 0<len(x)<=180 for x in f) or len(set(f))!=30:raise ValueError('invalid facts')
        state['facts']=f;state['attempting']=None;save();print('FACTS 30 valid seconds',round(secs,2),flush=True)
    facts=state['facts']
    for number,(group,n,lo,hi) in enumerate(GROUPS[len(state['blocks']):],start=len(state['blocks'])):
        schema={'type':'object','additionalProperties':False,'required':['cases'],'properties':{'cases':{'type':'array','minItems':n,'maxItems':n,'items':{'type':'object','additionalProperties':False,'required':['q','ids'],'properties':{'q':{'type':'string','maxLength':240},'ids':{'type':'array','minItems':lo,'maxItems':hi,'uniqueItems':True,'items':{'type':'integer','minimum':0,'maximum':29}}}}}}}
        requirement={'single':'Для каждого вопроса ровно один прямой достаточный источник.', 'compound':'Для каждого вопроса две независимые части или явная цепочка из 2–4 необходимых источников.', 'missing':'Похожая запись существует, но запрошенное конкретное значение отсутствует. ids пуст.', 'unseen':'Запрошенной информации нет вообще. ids пуст.'}[group]
        # Prior questions are withheld to keep prompt compact. The complete
        # schema validator refuses duplicates across blocks before scoring.
        prompt=f'Вот 30 пронумерованных вымышленных записей. Составь ровно {n} разных вопросов О ВЛАДЕЛЬЦЕ от первого лица. {requirement} Проверь по всем записям, укажи только необходимые индексы с нуля, не угадывай. Только cases.\n'+json.dumps([{'id':i,'text':x} for i,x in enumerate(facts)],ensure_ascii=False,separators=(',',':'))
        state['attempting']=group;save()
        out,secs=call(prompt,schema,1000,20261226+number)
        cases=out.get('cases')
        if type(cases) is not list or len(cases)!=n:raise ValueError('invalid cases count')
        for c in cases:
            if type(c) is not dict or set(c)!={'q','ids'} or type(c['q']) is not str or type(c['ids']) is not list or not lo<=len(c['ids'])<=hi or not all(type(i) is int and 0<=i<30 for i in c['ids']) or len(set(c['ids']))!=len(c['ids']):raise ValueError('invalid case')
        state['blocks'].append({'group':group,'cases':cases,'seconds':secs});state['attempting']=None;save();print('GROUP',group,'valid format',len(cases),'seconds',round(secs,2),flush=True)
    dataset={'author':'Local Qwen3.5 4B synthetic author; labels not independently human verified','candidate':a.candidate,'facts':facts,
             'cases':[dict(c,group=b['group']) for b in state['blocks'] for c in b['cases']]}
    validate(dataset,a.candidate)
    raw=json.dumps(dataset,ensure_ascii=False,indent=2).encode()
    with file.open('xb') as f:f.write(raw)
    print('AUTHOR_FORMAT_OK','30 facts','40 cases','SHA256',hashlib.sha256(raw).hexdigest(),flush=True)

if __name__=='__main__':main()
