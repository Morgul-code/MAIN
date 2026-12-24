"""Development only. Compare exact dense retrieval on the retired M3.2 blind set."""
from m33_models import BUILD, ROOT, BASE, EMBED, installed, serve, request, rss
import json
import math
import statistics
import sys
import time


def embed(tag, texts):
    data = request("embed", dict(model=tag, input=texts, truncate=False, options={"num_ctx": 2048}))
    vectors = data["embeddings"]
    assert len(vectors) == len(texts)
    return vectors


def bench(tag, proc):
    info = installed()[tag]
    data = json.loads((ROOT / "docs/M3.2_MEMORY_BLIND.json").read_text())
    facts, cases = data["facts"], data["cases"]
    questions = [row["q"] for row in cases]
    results = []
    for doc, prompt in [("", ""), (("title: none | text: " if tag == EMBED[1] else ""),
                                    ("task: search result | query: " if tag == EMBED[1] else
                                     "Instruct: Given a personal question, retrieve memories that answer it\nQuery: "))]:
        start = time.monotonic()
        index = [v for offset in range(0, len(facts), 16)
                 for v in embed(tag, [doc + t for t in facts[offset:offset+16]])]
        build = time.monotonic() - start
        peak = rss(proc.pid)
        vectors, times = [], []
        for i, query in enumerate(questions):
            start = time.monotonic()
            vectors.extend(embed(tag, [prompt + query]))
            times.append((time.monotonic()-start)*1000)
            if i % 10 == 0:
                peak = max(peak, rss(proc.pid))
        scores = [[round(math.sumprod(v, f), 5) for f in index] for v in vectors]
        top, total, found, null, pos, mrr = 0, 0, 0, [], [], []
        for row, case in zip(scores, cases):
            order = sorted(range(len(row)), key=row.__getitem__, reverse=True)
            truth = case["ids"]
            if not truth:
                null.append(max(row))
                continue
            top += order[0] in truth
            total += len(truth)
            found += len(set(order[:4]) & set(truth))
            pos.append(max(row))
            mrr.append(1/(1+min(order.index(i) for i in truth)))
        result = dict(tag=tag, digest=info["digest"], size=info["size"], doc=doc, query=prompt,
                      dim=len(index[0]), build52s=round(build, 3), p50ms=round(statistics.median(times), 2),
                      p95ms=round(sorted(times)[math.ceil(.95*len(times))-1], 2), peakObservedMiB=round(peak, 1),
                      loadedBytes=request("ps")["models"][0]["size"], top1=top, positive=len(pos), found4=found,
                      relevant=total, mrr=round(statistics.mean(mrr), 4), positiveMedian=statistics.median(pos),
                      negativeMedian=statistics.median(null))
        print(json.dumps(result), flush=True)
        results.append(result)
        path = BUILD / ("m33-" + tag.replace(":", "-") + ("-task" if prompt else "-raw") + ".json")
        path.write_text(json.dumps(dict(metrics=result, scores=scores)))
    (BUILD / ("m33-" + tag.replace(":", "-") + "-metrics.json")).write_text(json.dumps(results, indent=2))


if __name__ == "__main__":
    if sys.argv[1] not in EMBED + [BASE]:
        raise ValueError()
    with serve() as process:
        bench(sys.argv[1], process)
