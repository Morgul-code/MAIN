# Historical Qwen candidates: coverage reached, evidence gate not met

This is an actual experiment on the unchanged **opened historical**
108-question corpus, not independent review or a production result.
Fixture SHA256:
`4fab38fbd3e1baad0663f55d30273f87737e16b49dbea51c2f686efa9ddcbe4b`.

The pinned local Qwen3.5:4b-q4_K_M
(`d8b0f5e9760cd1682034f292d7ef72ec46f432149be0df7574bf2d6e92e38c04`)
was invoked with the exact previous compact-selector system prompt,
runtime Ollama 0.40.25, no cloud, CPU, all 54 invented records, six
questions per request, no expected labels or earlier results. Every
one of 18 blocks was valid (108/108 predictions), 757.73 seconds
aggregate wall time, median 36.08s per six-question block including the
cold first request. No retry. This is not a measured owner-Mac latency
or a practical production prompt-size contract.

Native comparison is actual per-query `RETRIEVE33` output from
[run 51777099489](https://github.com/Morgul-code/MAIN/actions/runs/51777099489)
job 160073744260, commit 043d351ff84c28a5a1c3a38a45dfa1fe42547af8.
All 108 row lists are retained; they reproduce 69 relevant / 94
returned, not reconstructed from labels. The proposed-only and strict
typed replays use candidate Swift code with the existing local
query eligibility guard and exact frozen proposal indices. The
counterfactual combination does not change any production decision.

| Diagnostic | Relevant/90 | Returned | Overall precision | Positive precision | Empty/36 |
|---|---:|---:|---:|---:|---:|
| Native hybrid | 69 | 94 | 73.40% | 87.34% | 21 |
| Raw Qwen | 65 | 91 | 71.43% | 83.33% | 28 |
| Candidate union, unverified | **81** | 126 | 64.29% | 79.41% | 19 |
| Native/Qwen agreement | 53 | 59 | 89.83% | 96.36% | 32 |
| Native + strict direct proposed supplement | 69 | 94 | 73.40% | 87.34% | 21 |

Raw Qwen adds 12 relevant rows and 20 false rows not returned by the
native ranker, accounting for an additional 32 candidates. The union
reaches 90% **candidate coverage**, but fails both precision thresholds
and correct-empty. It returns 45 false rows overall (native returned
25 false rows overall: 15 on questions labelled empty, 10 on positive
questions). The strict replay admits 0/90 relevant historical rows (most historical questions are untyped, and empty evidence cannot be called successful answerability); the strict rule supplement adds zero rows. The intersection
achieves the precision target only by losing 37 relevant records and
also narrowly fails correct-empty. None is suitable for production. To retain all 81 relevant rows with an overall precision of at least 85%, at most 14 false rows may remain, so at least 31 of the 45 false rows in the union must be refused, including false rows from the original native retrieval. The negative-question gate independently requires at least 33/36 correct empty.

The corpus's known semantic annotation discrepancies and second-person
owner/assistant ambiguity remain; preserve its original labels and
separate actual independent review. This is evidence that another
retrieval signal can find missed facts and that verification is the
bottleneck, **not** evidence that Qwen grants authority. A wider lexical
and embedding union already covered 88/90 (earlier stage diagnostic).
We must test explicit source support / atomic clause binding before
any model-selected evidence may enter the generator. More candidate
discovery alone is not the answer.

Artifacts:
- [All actual native predictions](DOT_NATIVE_043D_HISTORY_PREDICTIONS.json)
- [Actual Qwen proposals and block timings](DOT_HISTORICAL_MODEL_PROPOSALS.json)
- [Portable proposal replay](DOT_HISTORICAL_MODEL_REPLAY.json)
- [Counterfactual comparison](DOT_HISTORICAL_CANDIDATE_FUSION.json)

Reproduce comparison without a model:
`python3 -B scripts/dot_candidate_fusion.py --native docs/DOT_NATIVE_043D_HISTORY_PREDICTIONS.json --proposals docs/DOT_HISTORICAL_MODEL_PROPOSALS.json --replay docs/DOT_HISTORICAL_MODEL_REPLAY.json --output /tmp/fusion.json`.
No labels are used to choose union/intersection/supplement. Two unit
sanity tests exercise invalid ID rejection and handling clarification
and the four-record cap. The replay used the function-binding and venue
revision before the later software-use paraphrase correction; neither
affects the defined historical proposals or the native comparison.

Next probe: individual disputed question/source pairs, with a second
structured local Qwen call, exact literal supporting fragment if the
pair is judged supported. It is an opened diagnostic, with correlated
model errors possible; literal quote matching is necessary, never
sufficient, and the historical labels are not changed. If that model
also fails the required tradeoff, keep it out of the trusted fact path.
