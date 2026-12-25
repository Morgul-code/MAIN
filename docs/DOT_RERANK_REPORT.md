# Cross-encoder relevance experiment: rejected (25 December 2026)

Frozen protocol, corpus and script in commit 4d6b882e2a99ec63e9781d06f1f09d5a0e80ae8f,
before any inference. [Model publisher](https://huggingface.co/cross-encoder/mmarco-mMiniLMv2-L12-H384-v1)
revision and SHA-256 verified for both quantized ONNX (118,620,017 bytes)
and tokenizer (17,082,660 bytes). Genuine CPU ONNXRuntime 1.23.2,
tokenizers 0.22.1, four intra-op threads, no external inference.

All 36 questions × four synthetic candidate rows scored. Results below
use the rules fixed before inference; no threshold selected afterward.

| Set | Rule | Exact | Relevant recall | Overall precision | Correct empty |
| --- | --- | ---: | ---: | ---: | ---: |
| Previously opened 20 | Top 1 | 5/20 | 8/15 | 8/20 | 0/8 |
| Previously opened 20 | Top 2 | 0/20 | 12/15 | 12/40 | 0/8 |
| Previously opened 20 | Logit >= 0 | 6/20 | 2/15 | 2/8 | 5/8 |
| New 16 | Top 1 | 4/16 | 8/12 | 8/16 | 0/8 |
| New 16 | Top 2 | 3/16 | 11/12 | 11/32 | 0/8 |
| New 16 | Logit >= 0 | 2/16 | 2/12 | 2/12 | 2/8 |

On all positive queries, all relevant rows outranked all distractors only
12/20 times. Fixed threshold overall 4/20 precision, 4/27 recall and
7/16 correct empty. Median time per four-row query approximately 75 ms,
max 126 ms; model initialized in 640 ms on this Linux worker. This is not
a measured MacBook latency.

The model assigned +3.015 to a new jacket's color record when asked its
size, +4.982 to the sister's graduation date when asked the owner's own
graduation, +3.518 to a friend's balloon flight when asked the owner's
first flight. It gave a valid storage paraphrase -0.910 and valid material
-0.304. The same scores cannot provide safe abstention. Rank ordering also
lost the second compound answer in several cases. The new synthetic
examples are not independently reviewed.

**Decision:** do not integrate this model even as the sole shortlist
selector; it is fast but evidence quality is inadequate. No production
code or acceptance test was changed by this experiment. Keep separate
permission checks, typed evidence and the frozen M3.3 gate. Full raw
diagnostic scores in [DOT_RERANK_RESULTS.json](DOT_RERANK_RESULTS.json).
