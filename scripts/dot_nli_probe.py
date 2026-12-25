#!/usr/bin/env python3
"""Offline synthetic NLI probe. Not production memory authorization."""
import argparse
import hashlib
import json
from pathlib import Path
import statistics
import time

import numpy as np
import onnxruntime as ort
from tokenizers import Tokenizer

ROOT = Path(__file__).resolve().parents[1]
PINS = {
    "model_quantized.onnx": "55614f3c7da74184742eaa0006b978744437aa91de9ba4913db42f94d7844a8f",
    "tokenizer.json": "d0091a328b3441d754e481db5a390d7f3b8dabc6016869fd13ba350d23ddc4cd"
}
FULL_PINS = {
    "model.onnx": "79f8cda2b1230585a95ea0514a6f1bd21c5c986ba0529bb3261213a3e195fa6e",
    "tokenizer.json": "098c131bb4423163db239755e309facaa6850059f850f9f3d88a78344a4b631c"
}
FULL_REVISION = "0a71e92a985b6e1ad1828cf67ce9c459639c1dca"
FULL_CONFIG_BLOB = "43a6b699feac31f6eda6b77d6d605e7b4ebdb86e"
DATA_SHA = "b3860ddede58ce57a34f2267ab48dcc26fea36db324b7854b3bd79e15e6aa7b8"
CONFIG_BLOB = "c6b2a9ebeec877127ad50a3c88469599e6a887d0"
REVISION = "ca5daf3d11b6c4b3143b1f4602a2edfb64c3ad7e"
THRESHOLD = .90  # Fixed before running; do not calibrate on opened pairs.

def sha(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--variant", choices=["quantized","publisher"], default="quantized")
    parser.add_argument("--model-dir", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    model = args.model_dir
    full = args.variant == "publisher"
    pins = FULL_PINS if full else PINS
    config_blob = FULL_CONFIG_BLOB if full else CONFIG_BLOB
    revision = FULL_REVISION if full else REVISION
    for name, digest in pins.items():
        if sha(model/name) != digest:
            raise ValueError(f"unverified {name}")
    config = (model/"config.json").read_bytes()
    if hashlib.sha1(f"blob {len(config)}\0".encode()+config).hexdigest() != config_blob:
        raise ValueError("unverified config")
    if json.loads(config)["id2label"] != {"0":"entailment","1":"neutral","2":"contradiction"}:
        raise ValueError("unexpected label ordering")
    fixture = ROOT/"docs/DOT_NLI_STRESS.json"
    if sha(fixture) != DATA_SHA:
        raise ValueError("unverified frozen input")
    cases = json.loads(fixture.read_text())["pairs"]
    # Model input contains only propositions and evidence. No expected labels.
    inputs = [(c["premise"],c["hypothesis"]) for c in cases]
    tok = Tokenizer.from_file(str(model/"tokenizer.json"))
    tok.no_truncation()
    tok.no_padding()
    opts = ort.SessionOptions()
    opts.intra_op_num_threads = 3
    opts.inter_op_num_threads = 1
    started=time.perf_counter()
    session = ort.InferenceSession(str(model/("model.onnx" if full else "model_quantized.onnx")), sess_options=opts, providers=["CPUExecutionProvider"])
    loading=time.perf_counter()-started
    names={x.name for x in session.get_inputs()}
    if not names.issubset({"input_ids","attention_mask","token_type_ids"}) or "input_ids" not in names:
        raise ValueError(f"unexpected model inputs {names}")
    if [x.name for x in session.get_outputs()] != ["logits"]:
        raise ValueError("unexpected output")
    results=[]
    times=[]
    for i, (premise,hypothesis) in enumerate(inputs):
        started=time.perf_counter()
        enc=tok.encode(premise,hypothesis,add_special_tokens=True)
        if not 1 <= len(enc.ids) <= 256:
            raise ValueError("input would exceed diagnostic budget")
        data={"input_ids":np.array([enc.ids],dtype=np.int64),
              "attention_mask":np.array([enc.attention_mask],dtype=np.int64),
              "token_type_ids":np.array([enc.type_ids],dtype=np.int64)}
        logits=session.run(["logits"],{k:v for k,v in data.items() if k in names})[0]
        if logits.shape!=(1,3) or not np.isfinite(logits).all():
            raise ValueError("invalid logits")
        odds=np.exp(logits[0].astype(np.float64)-float(np.max(logits[0])))
        probs=odds/odds.sum()
        times.append((time.perf_counter()-started)*1000)
        results.append({"index":i,"entailment":float(probs[0]),"neutral":float(probs[1]),
                        "contradiction":float(probs[2]),"argmax":int(np.argmax(probs))})
    def score(pred):
        # Only after all inference do we consult reference labels.
        truth=[c["entails"] for c in cases]
        tp=sum(a and b for a,b in zip(pred,truth))
        fp=sum(a and not b for a,b in zip(pred,truth))
        tn=sum(not a and not b for a,b in zip(pred,truth))
        fn=sum(not a and b for a,b in zip(pred,truth))
        return {"tp":tp,"fp":fp,"tn":tn,"fn":fn,"precision":tp/(tp+fp) if tp+fp else 0,
                "recall":tp/(tp+fn),"false_approval":fp/(fp+tn),
                "incorrect_indices":[i for i,(a,b) in enumerate(zip(pred,truth)) if a!=b]}
    argmax=score([p["argmax"]==0 for p in results])
    strict=score([p["argmax"]==0 and p["entailment"]>=THRESHOLD for p in results])
    report={"variant":args.variant,"revision":revision,"fixture_sha256":DATA_SHA,"model_pins":pins,
            "model_load_s":loading,"median_ms":statistics.median(times),
            "argmax":argmax,"strict_threshold":THRESHOLD,"strict":strict,"predictions":results,
            "not_independent_retrieval_acceptance":True}
    with args.output.open("x") as f:
        json.dump(report,f,ensure_ascii=False,indent=2)
    print(json.dumps({k:v for k,v in report.items() if k!="predictions"},ensure_ascii=False))
if __name__=="__main__":
    main()
