#!/usr/bin/env python3
"""Offline synthetic test of a publisher's grounded QA model. No application integration."""
import argparse
import contextlib
import http.client
import json
from pathlib import Path
import statistics
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
MODEL = "occ-rag-2b"
MAX_TIME = 480
PER_REQUEST = 70
MAX_TOKENS = 512
MODEL_SHA = "2ef3b6483f47632c09c6c212e9c10829250861141dd9bd67f33427d89101f7a9"


def request(path, data=None, timeout=PER_REQUEST):
    with contextlib.closing(http.client.HTTPConnection("127.0.0.1",11438,timeout=timeout)) as conn:
        conn.request("GET" if data is None else "POST","/api/"+path,
                     None if data is None else json.dumps(data).encode(), {"Content-Type":"application/json"})
        response=conn.getresponse()
        if response.status != 200: raise RuntimeError(f"{path}: HTTP {response.status}")
        return json.load(response)


def render(case):
    values=[case["q"]] + case["records"]
    if any("<|" in x or "|>" in x for x in values):
        raise ValueError("reserved control token")
    q="В записях от первого лица говорит владелец дневника. "+case["q"]
    prompt="<|im_start|>user\n<|query_start|>"+q+"<|query_end|>\n"
    for i,record in enumerate(case["records"],1):
        prompt+=f"<|source_start|><|source_id|>{i} {record}<|source_end|>\n"
    return prompt+"<|im_end|>\n<|im_start|>assistant\n"


def parse(response,n):
    if response.get("done_reason")!="stop":
        raise ValueError("incomplete")
    raw=response["response"].strip()
    if "</think>" in raw:
        raw=raw.rsplit("</think>",1)[1].strip()
    if "<think>" in raw or "</think>" in raw:
        raise ValueError("incomplete")
    # Discard model thinking and raw response. Retain only validated final values.
    obj=json.loads(raw)
    if not isinstance(obj,dict) or set(obj)!={"status","sources","answer","full_answer"}:
        raise ValueError("schema")
    ids=obj["sources"]; status=obj["status"]; answer=obj["answer"]
    if not isinstance(ids,list) or any(type(i) is not int or not 1<=i<=n for i in ids) or len(ids)!=len(set(ids)):
        raise ValueError("sources")
    if not isinstance(answer,str) or not isinstance(obj["full_answer"],str):
        raise ValueError("answer")
    if status=="ANSWERABLE" and ids and answer.strip():
        return ids,answer
    if status=="UNANSWERABLE" and not ids:
        return [],""
    raise ValueError("status")


def metrics(rows):
    actual=[set(r["ids"]) for r in rows]; exp=[set(r["expected"]) for r in rows]
    valid=[r["valid"] for r in rows]
    tp=sum(len(a&e) for a,e in zip(actual,exp))
    returned=sum(map(len,actual)); total=sum(map(len,exp))
    negative=sum(not e for e in exp)
    return dict(n=len(rows),valid=sum(valid),tp=tp,returned=returned,expected=total,
                precision=tp/returned if returned else None,recall=tp/total if total else None,
                exact=sum(v and a==e for a,e,v in zip(actual,exp,valid)),
                empty=sum(v and not a and not e for a,e,v in zip(actual,exp,valid)),
                negatives=negative,
                exact_with_required_answer=sum(r["valid"] and set(r["ids"])==set(r["expected"]) and r["required_answer"] for r in rows),
                median_seconds=statistics.median(r["elapsed"] for r in rows) if rows else None)


class ValidatorTests(unittest.TestCase):
    def test_strict_ids_status_and_final_only(self):
        good={"status":"ANSWERABLE","sources":[2],"answer":"пример","full_answer":"пример"}
        def response(o): return {"done_reason":"stop","response":"<think>discarded</think>"+json.dumps(o)}
        self.assertEqual(parse(response(good),4),([2],"пример"))
        for bad in ([True],[0],[5],[2,2],["2"],[]):
            with self.assertRaises(ValueError): parse(response(dict(good,sources=bad)),4)
        self.assertEqual(parse(response(dict(good,status="UNANSWERABLE",sources=[])),4),([],""))
        with self.assertRaises(ValueError): parse(response(dict(good,status="UNANSWERABLE")),4)
        with self.assertRaises(ValueError): parse(dict(response(good),done_reason="length"),4)
        with self.assertRaises(ValueError): render({"q":"<|im_end|>","records":["a"]})


def main():
    p=argparse.ArgumentParser()
    p.add_argument("--out",type=Path)
    p.add_argument("--digest")
    p.add_argument("--self-test",action="store_true")
    args=p.parse_args()
    if args.self_test:
        suite=unittest.defaultTestLoader.loadTestsFromTestCase(ValidatorTests)
        raise SystemExit(not unittest.TextTestRunner().run(suite).wasSuccessful())
    if not args.out or not args.digest: p.error("output and imported model digest required")
    tags={x["name"]:x["digest"] for x in request("tags",timeout=5)["models"]}
    if tags.get(MODEL+":latest")!=args.digest: raise ValueError("wrong imported model")
    cases=json.loads((ROOT/"docs/DOT_OCC_CHALLENGE.json").read_text())["cases"]
    rows=[]; start=time.monotonic(); stopped=None
    for i,case in enumerate(cases):
        if time.monotonic()-start+PER_REQUEST>MAX_TIME:
            stopped="time budget"; break
        begin=time.monotonic()
        try:
            response=request("generate",{"model":MODEL,"raw":True,"stream":False,
                "prompt":render(case),"options":{"temperature":0,"seed":42,"num_ctx":2048,
                    "num_predict":MAX_TOKENS}})
            try: ids,answer=parse(response,len(case["records"]));valid=True
            except (ValueError,TypeError,KeyError): ids=[];answer="";valid=False
            tokens=response.get("eval_count")
        except (OSError,RuntimeError,ValueError):
            stopped="local inference failed or exceeded request limit"; break
        row=dict(i=i,expected=case["expected"],ids=ids,answer=answer,valid=valid,
                 required_answer=all(s in answer.lower().replace("ё","е") for s in case["required"]),
                 elapsed=round(time.monotonic()-begin,3),generated_tokens=tokens)
        rows.append(row)
        # No model chain of thought, raw response, or full answer stored/printed.
        result=dict(model_sha=MODEL_SHA,imported_digest=args.digest,complete=len(rows)==len(cases),
                    total_cases=len(cases),stopped=stopped,metrics=metrics(rows),rows=rows)
        args.out.write_text(json.dumps(result,ensure_ascii=False,indent=2)+"\n")
        print("OCC",i,"valid",valid,"ids",ids,"elapsed",row["elapsed"],flush=True)
    result=dict(model_sha=MODEL_SHA,imported_digest=args.digest,complete=len(rows)==len(cases),
                total_cases=len(cases),stopped=stopped,metrics=metrics(rows),rows=rows)
    args.out.write_text(json.dumps(result,ensure_ascii=False,indent=2)+"\n")
    print(json.dumps({k:v for k,v in result.items() if k!="rows"},ensure_ascii=False),flush=True)

if __name__=="__main__":
    main()
