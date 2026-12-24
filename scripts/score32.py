"""Score a captured run. Exit 1 for a quality failure, 2 for an invalid protocol."""
from pathlib import Path
import hashlib
import json
import math
import re
import sys

corpus = Path(__file__).resolve().parents[1] / "docs/M3.2_MEMORY_BLIND.json"
raw = corpus.read_bytes()
labels = json.loads(raw)["cases"]
digest = hashlib.sha256(raw).hexdigest()
matches = re.findall(r"^BLIND32 (\d+) (\d+) ([01]) (\[[\d, ]*\])$", Path(sys.argv[1]).read_text(), re.M)
if digest != "79c5ede42a2dda1c4515e0a56a51e1f89d90f3e47137e800ccb71088430faad2" or (
    [int(row[0]) for row in matches] != list(range(len(labels)))):
    sys.exit(2)
tp = returned = expected = empty = neg = exact = 0
predictions, times = [], []
for (_, us, ask, output), example in zip(matches, labels):
    ids, truth = json.loads(output), set(example["ids"])
    if len(set(ids)) != len(ids) or len(ids) > 4 or any(i not in range(52) for i in ids):
        sys.exit(2)
    times.append(int(us))
    predictions.append(dict(ids=ids, clarification=bool(int(ask))))
    exact += set(ids) == truth and ask == "0"
    if truth:
        tp += len(set(ids) & truth)
        expected += len(truth)
        returned += len(ids)
    else:
        empty += not ids and ask == "0"
        neg += 1
precision, recall = tp / max(returned, 1), tp / expected
passed = precision >= .85 and recall >= .90
def pct(p):
    return sorted(times)[math.ceil(len(times) * p)-1]
print(json.dumps(dict(sha256=digest, tp=tp, returned=returned, expected=expected, precision=precision,
                      recall=recall, correctEmpty=empty, negatives=neg, exact=exact, n=len(times),
                      p50us=pct(.5), p95us=pct(.95), passed=passed, predictions=predictions), indent=2))
sys.exit(0 if passed else 1)
