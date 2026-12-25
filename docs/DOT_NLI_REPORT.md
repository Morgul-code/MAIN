# Local multilingual NLI evidence-verifier experiment

No paid inference, real profile, external input or model deployment.
A verifier must not approve merely similar but unsupported personal facts.
The explicit-proposition task is easier than converting an arbitrary
natural question into a trustworthy hypothesis, so failure here rules out
using this model as the acceptance gate.

## Frozen diagnostic

Developer-authored 48 premise/hypothesis pairs across twelve synthetic
domains, 24 entailed and 24 not entailed. Includes wrong owner, swapped
numbers/time, unknown property, negation, hypothetical future, causal
substitution and offered/vs purchased goods. Fixture frozen before first
run, SHA256 b3860ddede58ce57a34f2267ab48dcc26fea36db324b7854b3bd79e15e6aa7b8.
No labels passed to tokenizer/model; scorer evaluates after predictions.
Two fixed policies: argmax is entailment, or entailment probability >=0.90
and argmax entailment. No threshold calibration/tuning on these pairs.

## Actual free offline CPU model

[Publisher MIT model](https://huggingface.co/MoritzLaurer/multilingual-MiniLMv2-L6-mnli-xnli)
and [ONNX conversion](https://huggingface.co/onnx-community/multilingual-MiniLMv2-L6-mnli-xnli-ONNX).
The quantized version is 107.4 MB, revision
ca5daf3d11b6c4b3143b1f4602a2edfb64c3ad7e; official full-precision export
428.1 MB, revision 0a71e92a985b6e1ad1828cf67ce9c459639c1dca.
All model/tokenizer bytes verified SHA256, config git blob verified,
label order checked (entailment, neutral, contradiction). No truncation,
actual ONNX Runtime 1.23.2 CPU and tokenizers 0.22.1, three threads.

| Variant / fixed policy | Correct approvals / 24 | False approvals / 24 | Precision | Recall |
|---|---:|---:|---:|---:|
| INT8 argmax | 2 | 6 | 25% | 8.33% |
| INT8 >= 0.90 | 0 | 0 | undefined (no approvals) | 0% |
| Publisher FP32 argmax | 21 | 14 | 60% | 87.5% |
| Publisher FP32 >= 0.90 | 18 | 13 | 58.06% | 75% |

INT8 median 7.15 ms/pair, load 0.66 s. Its sanity checks include very
low entailment for some identical Russian and English propositions,
so the original published FP32 format was tested on exactly the same
frozen cases rather than blaming the task or selecting a new model.
FP32 median 10.41 ms/pair, load 4.80 s. On this diagnostic it still
endorses unsupported facts at unacceptably high rates, including other
actors, missing dates/attributes and hypothetical actions. Speed is
adequate; evidence reliability is not. Both rejected for production
memory authority. A higher confidence alone does not solve false approval.

The diagnostic code (`scripts/dot_nli_probe.py`) is an offline probe
only; no new model dependency or call added to MAIN. This is not a
retrieval-acceptance measurement. Do not tune threshold to this opened
matrix, nor infer safety from the absence of INT8 approvals.
