"""Summarize synthetic Ollama runs. Free responses require a separate manual rubric."""
import json
import statistics
import math
import sys
from m33_models import BUILD, CHAT, EMBED, ROOT

data = []
for name in CHAT:
    path = BUILD / ("m33-" + name.replace(":", "-") + ".json")
    if not path.exists():
        continue
    info = json.loads(path.read_text())
    cases = info.pop("cases")
    times = sorted(row["elapsed"] for row in cases[1:])
    assert len(cases) == 17 and all(row["n"] == i for i, row in enumerate(cases))
    record = dict(**info, coldFirst=cases[0]["first"], p50First=statistics.median(c["first"] or c["elapsed"] for c in cases[1:]),
                  p50Seconds=statistics.median(times), p95Seconds=times[math.ceil(.95*len(times))-1],
                  medianRate=statistics.median(row["rate"] for row in cases[1:]),
                  finished=sum(row["finish"] == "stop" for row in cases),
                  jsonValid=sum(row.get("valid", False) for row in cases),
                  jsonExact=sum(row.get("exact", False) for row in cases),
                  repeats=sum(cases[i]["text"] == cases[14+i]["text"] for i in range(3)))
    print(name, {k:round(v,3) for k,v in record.items() if isinstance(v, (float, int))})
    # A truncated text is not an answer. Keep metrics but no unfinished drafts.
    record["cases"] = [{**c, "text": c["text"] if c.get("finish") == "stop" else None} for c in cases]
    data.append(record)
if sys.argv[1:] == ["export"]:
    assert len(data) == 4
    comparisons = [json.loads((BUILD / ("m33-" + model.replace(":", "-") + "-metrics.json")).read_text())
                   for model in EMBED]
    for i in range(17):
        assert len(set(m["cases"][i]["question"] for m in data)) == 1
    result = dict(synthetic=True, settings=dict(context=4096, seed=42, temperature=0, think=False, num_predict=256),
                  chat=data, embeddings=comparisons)
    (ROOT / "docs/M3.3_MODELS.json").write_text(json.dumps(result, indent=2, ensure_ascii=False)+"\n")
