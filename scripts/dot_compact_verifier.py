#!/usr/bin/env python3
"""Synthetic compact evidence selector using isolated local Qwen3.5.

Not a production verifier or independent acceptance. No model or account setup,
no external network, no automatic retries.
"""
import argparse
import contextlib
import hashlib
import http.client
import json
from pathlib import Path
import time

ROOT=Path(__file__).resolve().parents[1]
MODEL="qwen3.5:4b-q4_K_M"
DIGEST="d8b0f5e9760cd1682034f292d7ef72ec46f432149be0df7574bf2d6e92e38c04"
DATA_SHA="c1a67a8c1bec2d1de256e04540447b5850c6225628efbf927607064736a5d847"
SYSTEM="""Ты проверяешь только вымышленные личные записи владельца. Для каждого вопроса выбери номера записей, которые действительно подтверждают ответ или необходимы для явной связи предмета с его свойством. Не выбирай записи лишь на похожую тему. Отличай владельца от других людей, факт от плана, покупку от продажи, отрицание от утверждения, прошлое от настоящего. Если нужное значение отсутствует, неизвестно или лишь планируется, не выбирай его; для составного вопроса можно вернуть доказанные части без догадок. Если подтверждения нет, верни пустой список. Не сочиняй факты. Только JSON: answers — массив списков номеров, строго в порядке вопросов."""

def request(path, data=None, timeout=240):
    with contextlib.closing(http.client.HTTPConnection("127.0.0.1",11438,timeout=timeout)) as c:
        c.request("GET" if data is None else "POST","/api/"+path,
                  body=None if data is None else json.dumps(data,ensure_ascii=False).encode(),
                  headers={"Content-Type":"application/json"})
        response=c.getresponse()
        raw=response.read(2_000_001)
        if response.status!=200 or len(raw)>2_000_000: raise RuntimeError(f"local {path} failed {response.status}")
        return json.loads(raw)

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output",type=Path,required=True)
    args=parser.parse_args()
    raw=(ROOT/"docs/DOT_COMPACT_VERIFIER.json").read_bytes()
    if hashlib.sha256(raw).hexdigest()!=DATA_SHA: raise ValueError("fixture changed")
    data=json.loads(raw)
    if request("version")["version"]!="0.40.25": raise ValueError("runtime changed")
    models=[x for x in request("tags")["models"] if x["name"]==MODEL]
    if len(models)!=1 or models[0]["digest"]!=DIGEST: raise ValueError("unpinned local model")
    facts=data["facts"]
    rows=[]
    for number,block in enumerate(data["blocks"]):
        q=[c["q"] for c in block]  # No expected IDs sent.
        schema={"type":"object","additionalProperties":False,"required":["answers"],"properties":{
          "answers":{"type":"array","minItems":len(q),"maxItems":len(q),
                     "items":{"type":"array","minItems":0,"maxItems":4,"uniqueItems":True,
                              "items":{"type":"integer","minimum":0,"maximum":len(facts)-1}}}}}
        user=json.dumps({"records":[{"id":i,"text":v} for i,v in enumerate(facts)],
                         "questions":q},ensure_ascii=False,separators=(",",":"))
        start=time.monotonic()
        result=request("chat",{"model":MODEL,"stream":False,"think":False,"format":schema,
                               "messages":[{"role":"system","content":SYSTEM},{"role":"user","content":user}],
                               "options":{"temperature":0,"num_ctx":4096,"num_predict":128}},timeout=240)
        elapsed=time.monotonic()-start
        message=result.get("message",{}).get("content","")
        valid=False
        answers=None
        try:
            if result.get("done") is not True or result.get("done_reason")!="stop":
                raise ValueError("incomplete")
            decoded=json.loads(message)
            if set(decoded)!={"answers"} or len(decoded["answers"])!=len(q): raise ValueError("shape")
            answers=decoded["answers"]
            if not all(isinstance(a,list) and len(a)<=4 and all(type(i) is int and 0<=i<len(facts) for i in a)
                       and len(set(a))==len(a) for a in answers): raise ValueError("invalid IDs")
            valid=True
        except (ValueError,TypeError,KeyError):
            pass
        rows.append({"block":number,"valid":valid,"answers":answers if valid else None,
                     "raw":message,"seconds":elapsed,"eval_count":result.get("eval_count"),"prompt_eval_count":result.get("prompt_eval_count")})
        print("BLOCK",number,"valid",valid,"seconds",round(elapsed,2),flush=True)
    total=tp=returned=expected=exact=empty=negatives=0
    misses=[]
    for block, row in zip(data["blocks"],rows):
        if not row["valid"]: continue
        for c, selected in zip(block,row["answers"]):
            a,w=set(selected),set(c["ids"]);total+=1;tp+=len(a&w);returned+=len(a);expected+=len(w)
            exact+=a==w
            if not w: negatives+=1;empty+=not a
            if a!=w: misses.append({"q":c["q"],"expected":sorted(w),"actual":sorted(a)})
    report={"fixture_sha256":DATA_SHA,"model":MODEL,"digest":DIGEST,"valid_queries":total,
            "queries":sum(len(b) for b in data["blocks"]),"exact":exact,"tp":tp,"expected":expected,
            "returned":returned,"correct_empty":empty,"negatives":negatives,
            "precision":tp/returned if returned else None,"recall":tp/expected if expected else None,
            "misses":misses,"blocks":rows,"not_independent_retrieval_acceptance":True}
    with args.output.open("x") as f:json.dump(report,f,ensure_ascii=False,indent=2)
    print(json.dumps({k:v for k,v in report.items() if k not in ("blocks","misses")},ensure_ascii=False),flush=True)
if __name__=="__main__":main()
