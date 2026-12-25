# Offline semantic evidence experiment: partial result

Frozen before inference: 2e5b5bb8607cf942694992c582e55217ccab5d29. Challenge SHA-256
32ee922d44495356e152e09a115e8d59fc6b61a5af40a1b891b5cdce3b4bdb46.
20 synthetic development cases; not independent acceptance.

Actual local Ollama 0.40.25 (verified release archive), pinned Qwen3 1.7B
and EmbeddingGemma:300m, verified model manifests and layer hashes.
No external inference or real data. Candidate IDs and excerpts must correspond
exactly to the supplied records. Validator passed eight synthetic accept/reject
checks (unknown IDs, unrelated/empty quotes, extra fields, duplicate IDs,
non-string IDs fail closed). The experiment was interrupted after ten complete
paired cases; the remaining cases, including all negative queries, were not
completed. No complete coverage or negative/abstention metric is available.

| Completed cases 0–9 only | Top 3 embedding candidates | All four candidates |
|---|---:|---:|
| Exact | 6/10 | 5/10 |
| Relevant IDs | 10/12 | 10/12 |
| IDs returned | 12 | 14 |
| Precision | 83.33% | 71.43% |
| Recall | 83.33% | 83.33% |
| Valid schema + quotes | 9/10 | 9/10 |

Examples: in case 1 the model chose the correct telescope and unrelated reading
glasses; in case 3 it selected the correct freezing practice plus unrelated
kitchen facts. With all candidate records it added further false supports.
In case 4 the output failed rigid validation in both conditions. Case 8 omitted
one half of a compound question even with all candidates present.
Observed individual calls took tens of seconds on the CPU cloud (e.g. 14.5,
19.7, 24.9, 50.6 s). These are not measurements of the user's Mac.
Even this partial test shows that exact quotations and a constrained schema
cannot establish semantic entailment; the 1.7B model is not suitable as a
replacement for the current guarded verifier. Do not integrate it based on
this incomplete run. The full fixed experiment remains reproducible with
scripts/dot_semantic_probe.py. No thresholds/labels changed.

Independent P0 work in 167e52885176c75460f04fb1883cc28dbe89d0cc:
local operation-status lookup and 22/22 portable tests, no model invocation
or new receipt; native integration/restart smoke still requires validation.
Previous native run 51687163267 attempt 2: unit tests, signed bundle and
two-process restart passed; isolated real hybrid step still executing at
03:05 MSK. Newer status changes are not in that run.
