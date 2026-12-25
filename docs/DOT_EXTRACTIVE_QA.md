# Local extractive question-answering probe

Actual FP32 ONNX CPU [XLM-RoBERTa base SQuAD2 distilled](https://huggingface.co/deepset/xlm-roberta-base-squad2-distilled)
from the [ONNX conversion repository](https://huggingface.co/onnx-community/xlm-roberta-base-squad2-distilled-ONNX),
revision `484112fae76dde6ad01b640192d559cbc2d488e1`. Model SHA256
`41f21d9666108367128405c23429b3654f5e61a748c3e5fa6754d05cb13e1fc6`,
tokenizer SHA256 `3a56def25aa40facc030ea8b0b87f3688e4b3c39eb8b45d5702b3a1300fe2a20`.
ONNX Runtime 1.23.2, tokenizers 0.22.1, four CPU inference threads, no
cloud or network during inference, no personal data. Model 1,110,142,591
bytes, tokenizer 17,082,734 bytes. Training includes English SQuAD2;
Russian/owner-subject performance must be measured, not assumed.

The model consumes each exact question and source separately, returns
start/end logits, and ranks literal context spans of at most 24 tokens
against the CLS no-answer logit. Only real context offsets considered;
question and special tokens are excluded. Both zero and 2.2 margin are
reported without fitting a threshold. Margin is a heuristic logit
advantage, **not calibrated probability**. Input too long or invalid
logits fail rather than truncating. Three span/offset/negative tests pass.

Same 32 opened disputed historical pairs (12 labelled positive, 20
negative), all 32 inferred successfully. Model load 6.385 s; aggregate
actual per-pair inference 2.464 s, median 0.0687 s (cloud CPU only).
Compare three fixed experimental approaches:

| Method | True accepted | False accepted | Recall | Precision |
|---|---:|---:|---:|---:|
| Qwen 4B quote | 6 | 2 | 50% | 75% |
| Qwen 9B quote | 6 | 4 | 50% | 60% |
| Extractive QA, margin >0 | 6 | 2 | 50% | 75% |
| Extractive QA, margin >2.2 | 5 | 2 | 41.67% | 71.43% |
| QA >0 + 4B both agree | 4 | 0 | 33.33% | 100% |
| All three agree | 3 | 0 | 25% | 100% |
| Majority of three | 6 | 3 | 50% | 66.67% |
| Any of three | 9 | 5 | 75% | 64.29% |

Actual raw predictions: `DOT_EXTRACTIVE_QA.json`. High-margin mistakes
include an existing telescope as evidence the owner made it, and an
antique ceramic vase as a requested object of a different type. Exact
span extraction does not establish relation, actor, or factual actuality.
Agreement does remove some labelled false positives but loses too many
useful rows; the sample is small and opened, zero observed errors is not
a safety guarantee. **No production admission or paid dependency**.
The speed makes this a plausible candidate discovery/reranking helper,
which is distinct from verified evidence. Explore wider candidate sets
without relaxing the actual source checks; independently validate any
proposal before integrating it.

Actual padded-batch equivalence probe (four groups of eight on the same
32 pairs): 32/32 exact literal spans and offsets, 32/32 decisions at both
fixed margins, maximum scalar-versus-batch logit-margin difference 0.0.
CPU scalar inference 2.464 s, batch 2.754 s (about 12% slower in this
small run). No speed improvement claimed; batch memory bound eight, all
padding masked and excluded from span selection. Four extraction tests
pass, including padding. Raw comparison in `DOT_QA_BATCH.json`.
