# Disputed Qwen candidate pair adjudication

Completed actual offline CPU experiment with the same pinned Qwen3.5
4B quantized model and Ollama 0.40.25. Only the 32 disputed additional
historical candidate pairs (Qwen proposes, native does not return) were
sent: frozen historical scoring counts 12 relevant and 20 false.
Six requests, all valid, 331.89 seconds total. No labels, earlier scores
or answer IDs sent. Each pair includes one original synthetic question
and one original source record. A positive verdict additionally requires
a literal supporting quote; exact substring validation is separate.
No retries, no cloud, no paid requests.

| Policy | True retained | False retained | Precision |
|---|---:|---:|---:|
| Unfiltered extra proposals | 12/12 | 20/20 | 37.5% |
| Model pair verdict | 6/12 | 2/20 | 75% |
| Verdict with matching literal quote | 6/12 | 2/20 | 75% |

18/20 labelled false extras are refused, but half of the 12 relevant
extras are lost. Every accepted quote was literal; that did **not**
guarantee the semantic answer. One false approval substituted rock-age
analysis for analysis of specifically sedimentary rocks. Some disagreements
are themselves annotation concerns, e.g. a source about first seeing a
vase does not state why it was remembered; a source about a Europe-only
release does not directly state a vinyl record or reason for storage.
Other refusals miss legitimate paraphrases (pet food preparation,
fencing defense). Keep the original label set and these metrics;
do not reclassify old labels to claim acceptance.

Do not deploy the pair verifier or repeat the same model on the full
union merely to accumulate attempts. It is an opened diagnostic with
correlated errors, not an independent evaluator. Next priority is
a [structured source-backed claim view](DOT_M33_CLAIM_ARCHITECTURE_PROPOSAL.md)
and an independent, verified-label acceptance dataset. A stronger,
bounded synthetic adjudication can be evaluated separately if
justified and authorized.

[Actual 32-pair result and quotes](DOT_HISTORICAL_PAIR_ADJUDICATION.json).
The frozen experiment script is `scripts/dot_pair_verifier.py`,
SHA256 `54e41de4e985d16f0bd5f27aebc13575d23c29d7c9428fae247f9011a7f4e2a7`.
