#!/usr/bin/env python3
"""Opened diagnostic: ask the pinned local Qwen to check each disputed pair.
Only frozen synthetic historical questions and exact source records.
No expected labels or earlier model choices sent in the prompt.
A valid quote is necessary, never sufficient, for actual evidence authority.
"""
import argparse
import hashlib
import json
from pathlib import Path
import time
import math
import os
from dot_compact_verifier import ROOT, MODEL, DIGEST, request

MODELS = {MODEL: DIGEST, "qwen3.5:9b-q4_K_M": "56671c2ab9385f9cfcb404638e32cd62d88e3501d44822208363c010179a3c90"}
from dot_candidate_fusion import SHA, validate_ids

SYSTEM = """Ты проверяешь пары из вымышленных личных записей и вопросов о владельце записей. В старом учебном наборе «ты» обращено к этому владельцу. Для каждой пары отдельно реши, подтверждает ли запись фактический ответ хотя бы на одну независимую часть вопроса. Факт должен относиться к тому же человеку, предмету, действию, времени, состоянию и запрошенному значению. Не додумывай причины, вид, цену, место, прошлое или планы. Тематическая похожесть сама по себе не подтверждает ответ. Условное намерение не доказывает, что действие выполнено. Прямое отрицание может ответить на вопрос да/нет, но отсутствие данных не является отрицанием. Для положительного решения выпиши короткий ТОЧНЫЙ непрерывный фрагмент записи, который подтверждает ответ; не перефразируй. Для отрицательного решения quote — пустая строка. Только JSON: verdicts по порядку пар, у каждого supported (true/false), quote (строка)."""

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--native",type=Path,required=True)
    parser.add_argument("--proposals",type=Path,required=True)
    parser.add_argument("--mode",choices=("additions","union"),default="additions")
    parser.add_argument("--output",type=Path,required=True)
    parser.add_argument("--model", choices=tuple(MODELS), default=MODEL)
    parser.add_argument("--resume", action="store_true", help="Continue only unattempted blocks from an exact matching checkpoint")
    args = parser.parse_args()
    model_name = args.model
    digest = MODELS[model_name]
    raw = (ROOT/"docs/M3.3_MEMORY_BLIND.json").read_bytes()
    if hashlib.sha256(raw).hexdigest()!=SHA: raise ValueError("fixture changed")
    native_bytes=args.native.read_bytes()
    proposal_bytes=args.proposals.read_bytes()
    native=json.loads(native_bytes); proposal=json.loads(proposal_bytes); fixture=json.loads(raw)
    if native["fixture_sha256"]!=SHA or proposal["fixture_sha256"]!=SHA or proposal["complete"] is not True:
        raise ValueError("wrong or incomplete input")
    cases=fixture["cases"]; facts=fixture["facts"]; n=len(cases)
    if [r["i"] for r in native["predictions"]]!=list(range(n)) or [b["offset"] for b in proposal["blocks"]]!=list(range(0,n,6)) or not all(b["valid"] for b in proposal["blocks"]):
        raise ValueError("invalid input indices")
    a=validate_ids([r["ids"] for r in native["predictions"]],n,len(facts))
    b=validate_ids([p for block in proposal["blocks"] for p in block["answers"]],n,len(facts))
    keys=[(i,j) for i,(left,right) in enumerate(zip(a,b)) for j in sorted(set(right)-set(left) if args.mode=="additions" else set(left)|set(right))]
    if request("version")["version"]!="0.40.25": raise ValueError("runtime changed")
    model=[m for m in request("tags")["models"] if m["name"]==model_name]
    if len(model)!=1 or model[0]["digest"]!=digest: raise ValueError("unpinned local model")
    header={"fixture_sha256":SHA,"native_sha256":hashlib.sha256(native_bytes).hexdigest(),
            "proposal_sha256":hashlib.sha256(proposal_bytes).hexdigest(),"model":model_name,"digest":digest,
            "mode":args.mode,"pairs":len(keys)}
    blocks=[]
    if args.resume:
        checkpoint=json.loads(args.output.read_text())
        if any(checkpoint.get(k)!=v for k,v in header.items()):
            raise ValueError("checkpoint identity mismatch")
        blocks=checkpoint["blocks"]
        if type(blocks) is not list or not 0 < len(blocks) <= (len(keys)+5)//6:
            raise ValueError("checkpoint blocks")
        for number,block in enumerate(blocks):
            offset=number*6; group=keys[offset:offset+6]
            if type(block) is not dict or block.get("offset")!=offset or type(block.get("valid")) is not bool or not math.isfinite(block.get("seconds",-1)) or block["seconds"]<0:
                raise ValueError("invalid checkpoint block")
            rows=block.get("rows")
            if type(rows) is not list or len(rows)!=(len(group) if block["valid"] else 0):
                raise ValueError("checkpoint row count")
            for row,(i,j) in zip(rows,group):
                if (row.get("i"),row.get("row"))!=(i,j) or type(row.get("supported")) is not bool or type(row.get("quote")) is not str or len(row["quote"])>240 or (not row["supported"] and row["quote"]):
                    raise ValueError("checkpoint row mismatch")
                matched=row["supported"] and len(row["quote"].strip())>=3 and row["quote"] in facts[j]
                if row.get("quote_matched") is not matched:
                    raise ValueError("checkpoint quote mismatch")
        if len(blocks)==(len(keys)+5)//6:
            raise ValueError("all blocks already attempted; no retry")
    elif args.output.exists():
        raise ValueError("choose a new output file or explicit resume")
    for offset in range(len(blocks)*6,len(keys),6):
        group=keys[offset:offset+6]
        pairs=[{"question":cases[i]["q"],"record":facts[j]} for i,j in group]
        schema={"type":"object","additionalProperties":False,"required":["verdicts"],"properties":{
          "verdicts":{"type":"array","minItems":len(group),"maxItems":len(group),"items":{
            "type":"object","additionalProperties":False,"required":["supported","quote"],
            "properties":{"supported":{"type":"boolean"},"quote":{"type":"string","maxLength":240}}}}}}
        start=time.monotonic()
        result=request("chat",{"model":model_name,"stream":False,"think":False,"format":schema,
          "messages":[{"role":"system","content":SYSTEM},{"role":"user","content":json.dumps({"pairs":pairs},ensure_ascii=False,separators=(",",":"))}],
          "options":{"temperature":0,"num_ctx":4096,"num_predict":384}},timeout=240)
        secs=time.monotonic()-start
        try:
            d=json.loads(result["message"]["content"])
            verdicts=d["verdicts"]
            if result.get("done") is not True or result.get("done_reason")!="stop" or set(d)!={"verdicts"} or not isinstance(verdicts,list) or len(verdicts)!=len(group):
                raise ValueError("shape")
            if not all(isinstance(v,dict) and set(v)=={"supported","quote"} and type(v["supported"]) is bool and type(v["quote"]) is str and len(v["quote"])<=240 and (v["supported"] or v["quote"]=="") for v in verdicts):
                raise ValueError("invalid verdict")
            valid=True
        except (ValueError,TypeError,KeyError):
            verdicts=[];valid=False
        rows=[]
        if valid:
            for (i,j),v in zip(group,verdicts):
                exact=v["supported"] and len(v["quote"].strip())>=3 and v["quote"] in facts[j]
                rows.append({"i":i,"row":j,"supported":v["supported"],"quote":v["quote"],"quote_matched":exact})
        blocks.append({"offset":offset,"valid":valid,"seconds":secs,"eval_count":result.get("eval_count"),"rows":rows})
        print("BLOCK",offset//6+1,"/",(len(keys)+5)//6,"valid",valid,"seconds",round(secs,2),flush=True)
        report={**header,"complete":offset+len(group)==len(keys) and all(b["valid"] for b in blocks),"blocks":blocks}
        if report["complete"]:
            rows=[r for block in blocks for r in block["rows"]]
            expected=sum(j in cases[i]["ids"] for i,j in keys)
            for key in ("supported","quote_matched"):
                tp=sum(r[key] and r["row"] in cases[r["i"]]["ids"] for r in rows)
                fp=sum(r[key] and r["row"] not in cases[r["i"]]["ids"] for r in rows)
                report[key+"_metrics"]={"positive":expected,"negative":len(keys)-expected,"tp":tp,"fp":fp,"recall":tp/expected if expected else None,
                    "precision":tp/(tp+fp) if tp+fp else None}
        tmp=args.output.with_name(args.output.name+".tmp")
        tmp.write_text(json.dumps(report,ensure_ascii=False,indent=2)+"\n")
        os.replace(tmp,args.output)
    print(json.dumps({k:v for k,v in report.items() if k!="blocks"},indent=2),flush=True)
if __name__=="__main__":
    main()
