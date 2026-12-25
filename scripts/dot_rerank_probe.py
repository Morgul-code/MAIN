#!/usr/bin/env python3
"""Offline, non-authoritative ranking diagnostic; never integrated into MAIN."""
import argparse
import hashlib
import json
from pathlib import Path
import statistics
import time

ROOT = Path(__file__).resolve().parents[1]
PINS = {
    "model.onnx": "1825907d6c1a9001ff78124780bbde20a614a8c3df3b63409cf3c72c6fe5c8b4",
    "tokenizer.json": "62c24cdc13d4c9952d63718d6c9fa4c287974249e16b7ade6d5a85e7bbb75626",
}
CORPORA = ["DOT_SEMANTIC_CHALLENGE.json", "DOT_RERANK_CHALLENGE.json"]


def summarize(rows, rule):
    selected = [set(rule(r["ranking"])) for r in rows]
    expected = [set(r["expected"]) for r in rows]
    tp = sum(len(a & b) for a,b in zip(selected,expected))
    total = sum(map(len,expected))
    returned = sum(map(len,selected))
    negative = sum(not b for b in expected)
    return {
        "cases": len(rows), "exact": sum(a==b for a,b in zip(selected,expected)),
        "tp": tp, "returned": returned, "expected": total,
        "precision": tp/returned if returned else None, "recall": tp/total if total else None,
        "correct_empty": sum(not a and not b for a,b in zip(selected,expected)),
        "negative": negative,
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model-dir", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    import numpy as np
    import onnxruntime as ort
    from tokenizers import Tokenizer
    for name,pin in PINS.items():
        path=args.model_dir/name
        with path.open("rb") as file:
            if hashlib.file_digest(file,"sha256").hexdigest()!=pin:
                raise RuntimeError(f"Hash mismatch: {name}")
    tokenizer=Tokenizer.from_file(str(args.model_dir/"tokenizer.json"))
    tokenizer.enable_padding(pad_id=1,pad_token="<pad>")
    # Refuse truncation rather than silently dropping evidence.
    tokenizer.no_truncation()
    opts=ort.SessionOptions()
    opts.intra_op_num_threads=4
    opts.inter_op_num_threads=1
    start=time.monotonic()
    model=ort.InferenceSession(str(args.model_dir/"model.onnx"),sess_options=opts,providers=["CPUExecutionProvider"])
    loading=round(time.monotonic()-start,4)
    if {i.name for i in model.get_inputs()} != {"input_ids","attention_mask"}:
        raise RuntimeError("Unexpected ONNX inputs")
    results={}
    for filename in CORPORA:
        source=ROOT/"docs"/filename
        raw=source.read_bytes()
        rows=[]
        for i,c in enumerate(json.loads(raw)["cases"]):
            if len({r["id"] for r in c["records"]})!=len(c["records"]):
                raise ValueError("Duplicate candidate ID")
            begin=time.monotonic()
            enc=tokenizer.encode_batch([(c["q"],r["text"]) for r in c["records"]])
            if any(len(e.ids)>384 for e in enc):
                raise ValueError("Oversize input")
            logits=model.run(None,{"input_ids":np.array([e.ids for e in enc],dtype=np.int64),
                                   "attention_mask":np.array([e.attention_mask for e in enc],dtype=np.int64)})[0]
            if logits.shape!=(len(enc),1) or not np.isfinite(logits).all():
                raise RuntimeError("Wrong or invalid output")
            ranking=sorted([(r["id"],float(v)) for r,v in zip(c["records"],logits[:,0])],key=lambda x:-x[1])
            rows.append({"i":i,"tag":c["tag"],"expected":c["expected"],"ranking":ranking,"elapsed":round(time.monotonic()-begin,4)})
        def top2(r): return [p[0] for p in r[:2]]
        def positive(r): return [p[0] for p in r if p[1]>=0]
        results[filename]={"sha256":hashlib.sha256(raw).hexdigest(),
            "top1":summarize(rows,lambda r:[r[0][0]]),
            "top2":summarize(rows,top2),
            "logit_ge_zero":summarize(rows,positive),
            "positive_outranks_all_negatives":sum(bool(r["expected"]) and min(s for k,s in r["ranking"] if k in r["expected"])>max(s for k,s in r["ranking"] if k not in r["expected"]) for r in rows),
            "positive_queries":sum(bool(r["expected"]) for r in rows),
            "median_seconds_per_query":statistics.median(r["elapsed"] for r in rows),
            "max_seconds_per_query":max(r["elapsed"] for r in rows),"rows":rows}
    args.output.write_text(json.dumps({"runtime":ort.__version__,"model_load_seconds":loading,"results":results},ensure_ascii=False,indent=2)+"\n")
    for filename,r in results.items():
        print(filename,json.dumps({k:v for k,v in r.items() if k!="rows"},ensure_ascii=False),flush=True)

if __name__=="__main__":
    main()
