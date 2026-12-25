#!/usr/bin/env python3
"""Compare frozen historical proposal sets against one completed native run.
Counterfactual diagnostics only; never authorizes or deploys a memory row.
Labels are used for scoring, never to choose prediction sets.
"""
import argparse
import hashlib
import json
from pathlib import Path
from dot_proposal_replay import score, ROOT

FIXTURE = ROOT / "docs/M3.3_MEMORY_BLIND.json"
SHA = "4fab38fbd3e1baad0663f55d30273f87737e16b49dbea51c2f686efa9ddcbe4b"

def validate_ids(rows, count, fact_count, limit=4):
    if len(rows) != count:
        raise ValueError("incomplete prediction set")
    for p in rows:
        if not isinstance(p, list) or len(p) > limit or any(type(i) is not int or i < 0 or i >= fact_count for i in p) or len(set(p)) != len(p):
            raise ValueError("invalid prediction IDs")
    return rows

def compare(cases, native, proposals, strict, clarification):
    union = [list(dict.fromkeys(a+b)) for a,b in zip(native,proposals)]
    shared = [[i for i in a if i in b] for a,b in zip(native,proposals)]
    # Only supplement with independently rule-admitted proposed rows, and
    # never alter a native clarification or exceed the original four-row cap.
    supplement = []
    for a,b,conflict in zip(native,strict,clarification):
        combined = list(dict.fromkeys(a+b))
        supplement.append(a if conflict or len(combined)>4 else combined)
    # A clarification remains a separate unresolved outcome even with zero
    # returned IDs. Report counts explicitly, not as successful empty.
    metrics = {k:score(cases,p) for k,p in {
        "native":native, "qwen_raw":proposals, "candidate_union_unbounded":union,
        "agreement":shared, "strict_supplement_diagnostic":supplement}.items()}
    for key in ("native","agreement","strict_supplement_diagnostic","candidate_union_unbounded"):
        metrics[key]["clarifications"] = sum(clarification)
        # Native ambiguity is never treated as success, regardless of union.
        for c,p,conflict in zip(cases, {"native":native,"agreement":shared,"strict_supplement_diagnostic":supplement,"candidate_union_unbounded":union}[key], clarification):
            if conflict and set(c["ids"]) == set(p):
                metrics[key]["exact"] -= 1
                if not c["ids"]:
                    metrics[key]["correct_empty"] -= 1
    additions = [set(b)-set(a) for a,b in zip(native,proposals)]
    return {"metrics":metrics,
            "qwen_additional_relevant":sum(len(a & set(c["ids"])) for a,c in zip(additions,cases)),
            "qwen_additional_false":sum(len(a - set(c["ids"])) for a,c in zip(additions,cases)),
            "qwen_union_exceeds_four":sum(len(p)>4 for p in union),
            "strict_supplement_adds":sum(len(set(b)-set(a)) for a,b in zip(native,supplement)),
            "not_a_production_candidate":True}

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--native",type=Path,required=True)
    parser.add_argument("--proposals",type=Path,required=True)
    parser.add_argument("--replay",type=Path,required=True)
    parser.add_argument("--output",type=Path,required=True)
    args = parser.parse_args()
    raw = FIXTURE.read_bytes()
    if hashlib.sha256(raw).hexdigest()!=SHA:
        raise ValueError("fixture changed")
    data = json.loads(raw)
    native = json.loads(args.native.read_bytes())
    proposal_bytes = args.proposals.read_bytes()
    proposals = json.loads(proposal_bytes)
    replay = json.loads(args.replay.read_bytes())
    if any(d.get("fixture_sha256")!=SHA for d in (native,proposals,replay)) or not proposals.get("complete") or replay.get("proposal_sha256")!=hashlib.sha256(proposal_bytes).hexdigest():
        raise ValueError("invalid fixture or incomplete replay")
    cases = data["cases"]
    n = len(cases); f = len(data["facts"])
    if [r["i"] for r in native["predictions"]] != list(range(n)) or [r["i"] for r in replay["predictions"]] != list(range(n)):
        raise ValueError("indices mismatch")
    if [b["offset"] for b in proposals["blocks"]] != list(range(0,n,6)) or not all(b["valid"] for b in proposals["blocks"]):
        raise ValueError("missing or invalid proposal block")
    a = validate_ids([r["ids"] for r in native["predictions"]],n,f)
    b = validate_ids([p for block in proposals["blocks"] for p in block["answers"]],n,f)
    strict = validate_ids([r["strict"] for r in replay["predictions"]],n,f)
    if any(not set(s).issubset(p) for s,p in zip(strict,b)):
        raise ValueError("unexpected strict admission outside proposals")
    result = compare(cases,a,b,strict,[r["clarification"] for r in native["predictions"]])
    result.update(fixture_sha256=SHA,native_commit=native["commit"],native_run=native["run"],
                  native_job=native["job"],native_file_sha256=hashlib.sha256(args.native.read_bytes()).hexdigest(),
                  proposal_file_sha256=hashlib.sha256(proposal_bytes).hexdigest(),
                  replay_file_sha256=hashlib.sha256(args.replay.read_bytes()).hexdigest())
    args.output.write_text(json.dumps(result,indent=2)+"\n")
    print(json.dumps(result,indent=2))
if __name__=="__main__":
    main()
