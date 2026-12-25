# Offline cross-encoder exploration (25 December 2026)

This is a non-production diagnostic frozen before inference. No changes to
the historical M3.3 tests, thresholds, or authorization. The Qwen3 verifier
was inconclusive and is not deployed.

Use the original publisher's Apache-2.0 multilingual [MiniLMv2 mMARCO
cross-encoder](https://huggingface.co/cross-encoder/mmarco-mMiniLMv2-L12-H384-v1)
revision 1427fd652930e4ba29e8149678df786c240d8825, CPU quantized ONNX
and tokenizer hashes fixed in the script. Only local ONNXRuntime and
tokenizers; no remote code, no model service, no personal data. Not a
generative answer engine.

Inputs: the previously opened 20-case semantic challenge, plus 16 new
synthetic cases authored before scoring. Each question is scored against
all four facts separately; labels are never supplied to the model. Record
exact selection, relevant-row recall, overall precision and true-empty
count for unconditionally choosing top 1, top 2, and all scores >= 0
(logistic midpoint, not calibrated for this domain). Also count positive
queries in which **all** relevant rows outrank **all** distractors, and
latency. Do not select or tune a cutoff on these results. The fixed ranking
does not by itself establish entailment or authorize evidence. New cases
are prospective developer tests, not independent external annotation.

If scores do not cleanly distinguish missing facts, wrong owners, predicates
or compound parts, reject evidence-selection integration. Even if ranking
works, its role can only be candidate prioritization behind the existing
consent and evidence checks; independent unseen benchmarks and native
latency must pass before product integration. No inference in CI.
