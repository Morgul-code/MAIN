#!/usr/bin/env python3
"""Measure the pinned compact Qwen on the opened frozen historical corpus.
No labels sent; synthetic only; proposal diagnostic, not native acceptance.
Requires the verified local Ollama instance. No network except loopback.
"""
import argparse
import hashlib
import json
from pathlib import Path
import time
from dot_compact_verifier import ROOT, MODEL, DIGEST, SYSTEM, request
from dot_proposal_replay import score

SHA = "4fab38fbd3e1baad0663f55d30273f87737e16b49dbea51c2f686efa9ddcbe4b"

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    raw = (ROOT / "docs/M3.3_MEMORY_BLIND.json").read_bytes()
    if hashlib.sha256(raw).hexdigest() != SHA:
        raise ValueError("frozen fixture changed")
    data = json.loads(raw)
    if request("version")["version"] != "0.40.25":
        raise ValueError("runtime changed")
    matches = [m for m in request("tags")["models"] if m["name"] == MODEL]
    if len(matches) != 1 or matches[0]["digest"] != DIGEST:
        raise ValueError("unpinned local model")
    records = [{"id":i,"text":v} for i,v in enumerate(data["facts"])]
    cases = data["cases"]
    blocks = []
    # Independent requests with unchanged prompt; batching does not let the
    # model see expected answers, prior ranking, or any previous response.
    for offset in range(0,len(cases),6):
        questions = [x["q"] for x in cases[offset:offset+6]]
        schema = {"type":"object","additionalProperties":False,"required":["answers"],"properties":{
            "answers":{"type":"array","minItems":len(questions),"maxItems":len(questions),
                "items":{"type":"array","minItems":0,"maxItems":4,"uniqueItems":True,
                         "items":{"type":"integer","minimum":0,"maximum":len(records)-1}}}}}
        user = json.dumps({"records":records,"questions":questions},ensure_ascii=False,separators=(",",":"))
        start = time.monotonic()
        result = request("chat",{"model":MODEL,"stream":False,"think":False,"format":schema,
                       "messages":[{"role":"system","content":SYSTEM},{"role":"user","content":user}],
                       "options":{"temperature":0,"num_ctx":4096,"num_predict":128}},timeout=240)
        elapsed = time.monotonic()-start
        message = result.get("message",{}).get("content","")
        answers = None
        try:
            d = json.loads(message)
            a = d["answers"]
            if result.get("done") is not True or result.get("done_reason")!="stop" or set(d)!={"answers"} or not isinstance(a,list) or len(a)!=len(questions):
                raise ValueError("invalid shape or incomplete")
            if not all(isinstance(p,list) and len(p)<=4 and all(type(i) is int and 0<=i<len(records) for i in p) and len(set(p))==len(p) for p in a):
                raise ValueError("invalid IDs")
            answers = a
        except (ValueError,TypeError,KeyError):
            pass
        block = {"offset":offset,"valid":answers is not None,"answers":answers,
                 "seconds":elapsed,"eval_count":result.get("eval_count"),"prompt_eval_count":result.get("prompt_eval_count")}
        blocks.append(block)
        print("BLOCK",offset//6+1,"/",(len(cases)+5)//6,"valid",block["valid"],"seconds",round(elapsed,2),flush=True)
        # Preserve evidence of partial runs as partial; never score missing blocks.
        report = {"fixture_sha256":SHA,"model":MODEL,"digest":DIGEST,"blocks":blocks,
                  "complete": offset+len(questions)==len(cases) and all(b["valid"] for b in blocks)}
        if report["complete"]:
            report["metrics"] = score(cases,[p for b in blocks for p in b["answers"]])
        args.output.write_text(json.dumps(report,indent=2)+"\n")
    print(json.dumps({k:v for k,v in report.items() if k != "blocks"},indent=2),flush=True)

if __name__ == "__main__":
    main()
