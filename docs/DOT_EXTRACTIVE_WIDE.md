# Wide candidate reranking: actual 2,520 local QA comparisons

The actual c078 portable historical run saved a wider diagnostic union
of up to 20 text + 20 vector candidates per clause. It covered 88/90
known relevant rows but was never accepted as evidence. Exported exact
query candidate IDs and final original output in
`DOT_WIDE_CANDIDATES_C078.json` (SHA256
`ea3a8ea711853d3ad95aad944b38e23e30352ad2fd6ad3bb631e163bfa496e2e`).
The export was obtained from complete existing query-only stage logs;
no additional embedding run, labels, or candidate selection based on
expected answers. Two role-gated queries had no candidate IDs and
remain gated. The frozen pool contains 2,520 query-record pairs.

Actual FP32 ONNX extractive QA from `DOT_EXTRACTIVE_QA.md` evaluated
all 2,520 pairs in 375.52 seconds on four CPU threads. Each query is
presented as originally stated, not a model-derived clause or answer.
Rank by the best literal context span's margin over the CLS null logit;
fixed thresholds >0 or >2.2, fixed top4/top8, no threshold fitting.
No runtime or source data leaves the isolated computer.

| Diagnostic | Relevant/90 | Returned candidate rows | False rows | Overall precision | Correct empty/36 |
|---|---:|---:|---:|---:|---:|
| Original portable retrieval (production) | 69 | 93 | 24 | 74.19% | 22 |
| QA margin >0, top4 | 35 | 178 | 143 | 19.66% | 21 |
| QA margin >2.2, top4 | 28 | 134 | 106 | 20.90% | 23 |
| QA margin >0, top8 | 37 | 246 | 209 | 15.04% | 21 |
| QA top8, no threshold | 80 | 840 | 760 | 9.52% | 1 |
| Original + QA margin >0 top4 | 76 | 232 | 156 | 32.76% | 16 |
| Original + unthresholded top8 | 85 | 848 | 763 | 10.02% | 1 |

Unthresholded shortlist plus current retrieval has 85/90 candidate
coverage (94.44%) with 848 candidate rows out of 2,520 (66.35% fewer).
It loses three relevant rows versus the original wider pool (88/90).
This only supports a possible **bounded candidate stage before a genuinely
stronger evidence verifier**. It is not a usable replacement for ranking
or proof. In particular confidence margin selects many unrelated facts,
and thresholding harms recall. Do not send all eight proposals as model
context, weaken source permissions, or call any candidate-only confusion
matrix an acceptance pass. Current production retrieval unchanged.

Results/complete four-row diagnostics in `DOT_EXTRACTIVE_WIDE.json`.
Raw selected IDs and margin arrays in four referenced row files; each
part has its own SHA256. Margin values rounded to six decimal places for
storage, actual selections made with unrounded logits. Corpus labels
unchanged. No real data, paid request, or independent acceptance. The
experiment uses an earlier scalar version of the script, before adding
atomic per-query checkpoint/resume; scoring and ranking algorithm
unchanged.
