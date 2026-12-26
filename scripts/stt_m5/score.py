"""Score one complete pass from the two probe logs, or replay a saved TSV."""
import csv
from pathlib import Path
import re
from statistics import median
import sys


def words(s):
    return re.findall(r"\w+", s.casefold().replace("ё", "е"))


def distance(a, b):
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        prev, row = row, [i]
        for j, y in enumerate(b, 1):
            row.append(min(row[-1] + 1, prev[j] + 1, prev[j-1] + (x != y)))
    return row[-1]


def score(paths):
    with Path(__file__).with_name("corpus.tsv").open() as f:
        corpus = list(csv.reader(f, delimiter="\t"))
    results = {"MAIN_STT": {}, "PARAKEET": {}}
    for path in paths:
        for line in Path(path).read_text().splitlines():
            engine, *data = line.split("\t", 3)
            if engine not in results:
                continue
            idx, ms, text = data
            i = int(idx)
            if i in results[engine]:
                raise ValueError(f"duplicate {engine} {i}")
            ref = words(corpus[i][2])
            results[engine][i] = (len(ref), distance(ref, words(text)), int(ms))
    for name, run in results.items():
        if set(run) != set(range(len(corpus))):
            raise ValueError(f"incomplete {name}")
        for group in ["normal", "fast", "casual", "all"]:
            counts, errors, times = zip(*(run[i] for i, row in enumerate(corpus)
                                          if group in ("all", row[0])))
            print(name, group, f"{sum(errors)}/{sum(counts)} = {sum(errors)/sum(counts):.2%}",
                  f"median {median(times)} ms")
        print("warm median", median(v[2] for i, v in run.items() if i))


if __name__ == "__main__":
    score(sys.argv[1:])
