"""Private explicitly supplied synthetic review corpus. No model or account access."""
import hashlib
import json
from pathlib import Path
import re
import statistics
from dot_score_retrieval import score

MAX_BYTES = 1_000_000


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate JSON key")
        result[key] = value
    return result


def normalized(value):
    return " ".join(value.lower().replace("ё", "е").split())


def text_ok(value, max_length):
    return type(value) is str and 0 < len(value) <= max_length and bool(value.strip()) and all(ord(ch) >= 32 for ch in value)


def read_dataset(path: Path, sha: str, candidate: str):
    if not re.fullmatch(r"[a-f0-9]{64}", sha) or not path.is_file():
        raise ValueError("expected lowercase SHA256 and regular file")
    with path.open("rb") as f:
        raw = f.read(MAX_BYTES + 1)
    if len(raw) > MAX_BYTES or hashlib.sha256(raw).hexdigest() != sha:
        raise ValueError("dataset too large or hash mismatch")
    return validate(json.loads(raw, object_pairs_hook=unique_object), candidate)


def validate(data, candidate):
    if type(data) is not dict or set(data) != {"author","candidate","facts","cases"}:
        raise ValueError("expected author, candidate, facts, cases")
    if not re.fullmatch(r"[a-f0-9]{40}",candidate) or not text_ok(data["author"],120) or data["candidate"] != candidate:
        raise ValueError("author or candidate mismatch")
    facts, cases = data["facts"], data["cases"]
    if type(facts) is not list or not 30 <= len(facts) <= 200 or not all(text_ok(f,1200) for f in facts):
        raise ValueError("30–200 synthetic facts required")
    if len({normalized(f) for f in facts}) != len(facts):
        raise ValueError("duplicate facts")
    if type(cases) is not list or not 40 <= len(cases) <= 250:
        raise ValueError("40–250 cases required")
    groups = {"single":0,"compound":0,"missing":0,"unseen":0}
    seen = set()
    for c in cases:
        if type(c) is not dict or set(c) != {"q","ids","group"} or not text_ok(c["q"],500):
            raise ValueError("invalid case shape")
        q = normalized(c["q"]).rstrip("?!. ")
        if not q or q in seen:
            raise ValueError("duplicate question")
        seen.add(q)
        ids, group = c["ids"], c["group"]
        if type(group) is not str or group not in groups or type(ids) is not list or len(ids)>4:
            raise ValueError("invalid group or evidence count")
        if any(type(i) is not int or not 0 <= i < len(facts) for i in ids) or len(set(ids))!=len(ids):
            raise ValueError("invalid evidence IDs")
        if not ((group=="single" and len(ids)==1) or (group=="compound" and 2<=len(ids)<=4) or
                (group in {"missing","unseen"} and not ids)):
            raise ValueError("label does not match group")
        groups[group]+=1
    if groups["single"]<12 or groups["compound"]<8 or groups["missing"]<10 or groups["unseen"]<10:
        raise ValueError("minimum 12 single, 8 compound, 10 missing and 10 unseen")
    return data


def query_only(data):
    return {"facts":data["facts"],"cases":[{"q":c["q"]} for c in data["cases"]]}


def review_result(data, log, *, candidate, corpus_sha, model, smoke=False):
    rows = []
    for line in log.splitlines():
        if not line.startswith("DOTRETRIEVE"):
            continue
        m=re.fullmatch(r'DOTRETRIEVE (\d+) (\d+) ([01]) (\[.*\])',line)
        if not m:
            raise ValueError("malformed prediction line")
        i, us, clarify = map(int,m.groups()[:3])
        ids=json.loads(m[4])
        if type(ids) is not list or any(type(v) is not int for v in ids):
            raise ValueError("malformed prediction IDs")
        rows.append({"i":i,"us":us,"clarification":bool(clarify),"ids":ids})
    metrics = score(data,log,"DOTRETRIEVE")
    rows.sort(key=lambda r:r["i"])
    return {
        "candidate":candidate,"corpus_sha256":corpus_sha,"model_digest":model,
        "mode":"opened-format-smoke" if smoke else "reviewer-supplied",
        "metrics":metrics,"median_us":statistics.median(r["us"] for r in rows),
        "gate_passed": bool(not smoke and metrics["passed"] and metrics["overallSafetyPrecisionPassed"]),
        "independence_verified_by_runner":False,
        "predictions":rows,
    }
