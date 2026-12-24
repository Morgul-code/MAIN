"""Resume the sealed test using the same scorer. No row or label changes."""
import hashlib
import json
import math
import os
import re
import subprocess
import sys
import time
import m33_models as runtime
from m33_models import ROOT, BUILD

os.umask(0o077)
mode = "final"
stem = ROOT / "docs/M3.3"
log = BUILD / "m33-guarded.log"
resume = sys.argv[1:] == ["--resume"]
assert resume or not sys.argv[1:]
prefix = ""
if resume:
    raw = (BUILD / "m33-final.log").read_bytes()
    assert hashlib.sha256(raw).hexdigest() == "d23b1d5e75d1ddd6ff4ba8fd2bbc32f2380c30cdae8f6020737c57686b5e6937"
    prefix = raw.decode()
offset = len(re.findall(r"^RETRIEVE33 ", prefix, re.M))
assert not resume or offset == 12
runtime.PORT = 11438
runtime.ENV["OLLAMA_HOST"] = "127.0.0.1:11438"
output = BUILD / ("m33-" + mode + "-results.json")
if mode.startswith("final"):
    from m33_blind import validate
    validate(sealed=True)
peak = 0
with runtime.serve() as server, log.open("w") as out:
    if mode != "final-lexical":
        assert runtime.installed()["embeddinggemma:300m"]["digest"] == runtime.PINS["embeddinggemma:300m"]
    with subprocess.Popen(["scripts/test.sh", "--no-parallel", "--filter", "GuardedSearchTests"], stdout=out, stderr=out, cwd=ROOT,
                          env=dict(os.environ, MAIN_M33_RUN=mode, M33_OFFSET=str(offset))) as test:
        while test.poll() is None:
            peak = max(peak, runtime.rss(server.pid))
            time.sleep(.25)
        if test.returncode:
            sys.exit("test failed, see " + log.name)
text = prefix + "\n" + log.read_text()
print("resumed", offset, "guarded queries", re.findall(r"^GATED33 (\d+)", text, re.M))
if mode.startswith("final"):
    raw = (stem.parent / (stem.name + "_MEMORY_BLIND.json")).read_bytes()
    if mode.startswith("final"):
        validate(sealed=True)
    corpus = json.loads(raw)
    labels = corpus["cases"]
    digest = hashlib.sha256(raw).hexdigest()
    predictions = re.findall(r"^RETRIEVE33 (\d+) (\d+) ([01]) (\[[\d, ]*\])$", text, re.M)
    assert [int(r[0]) for r in predictions] == list(range(len(labels)))
    tp = returned = expected = empty = neg = exact = wrong = 0
    times, items = [], []
    for (_, us, ask, answer), label in zip(predictions, labels):
        ids, truth = json.loads(answer), set(label["ids"])
        assert len(set(ids)) == len(ids) <= 4 and all(i in range(len(corpus["facts"])) for i in ids)
        times.append(int(us))
        items.append(dict(ids=ids, clarification=bool(int(ask))))
        exact += set(ids) == truth and ask == "0"
        if truth:
            tp += len(set(ids) & truth)
            expected += len(truth)
            returned += len(ids)
        else:
            empty += not ids and ask == "0"
            neg += 1
            wrong += len(ids)
    p, r = tp/max(1, returned), tp/expected
    result = dict(mode=mode, sha256=digest, tp=tp, returned=returned, expected=expected, precision=p, recall=r,
                  correctEmpty=empty, negatives=neg, falseRows=wrong, overallPrecision=tp/max(1, returned+wrong),
                  exact=exact, n=len(times), coldUs=times[0], p50us=sorted(times[1:])[(len(times)-2)//2],
                  p95us=sorted(times[1:])[math.ceil(.95*(len(times)-1))-1], ollamaPeakMiB=round(peak, 1),
                  passed=p >= .85 and r >= .9 and empty/neg >= .9)
    if mode.startswith("final"):
        stats = {}
        for case, pred in zip(labels, items):
            row = stats.setdefault(case["group"], {"n": 0, "exact": 0, "tp": 0, "expected": 0, "returned": 0})
            row["n"] += 1
            row["exact"] += not pred["clarification"] and set(pred["ids"]) == set(case["ids"])
            row["tp"] += len(set(pred["ids"]) & set(case["ids"]))
            row["expected"] += len(case["ids"])
            row["returned"] += len(pred["ids"])
        result["groups"] = stats
    print(result)
    result["predictions"] = items
output.write_text(json.dumps(result, indent=2) + "\n")
if not result.get("passed", True):
    sys.exit(1)
