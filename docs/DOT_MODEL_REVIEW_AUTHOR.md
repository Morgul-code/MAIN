# Fresh model-authored synthetic diagnostic

Independent human/reviewer acceptance is still required. As an additional
way to test new unseen wording without waiting for a user to write a
fixture, `dot_model_review_author.py` requests a new corpus from the
pinned local Qwen3.5:4b-q4_K_M model (Ollama 0.40.25, no cloud). The
model receives only a generic synthetic authorship prompt, never MAIN
source code, existing corpora, metrics, or previous model decisions.
It first authors 30 invented statements. It then generates separate
question groups (12 single, 8 compound, 10 missing, 10 unseen) with
strict JSON schema and zero-based evidence IDs. Each block is stored in
an external private checkpoint; incomplete/invalid attempted blocks do
not automatically retry. The exact candidate SHA is attached to the
external result after schema validation. Do not publish the corpus in the
repository or read the questions/labels before evaluating the frozen
candidate. The reviewer scorer can then evaluate it query-only using the
portable preflight, with aggregate metrics reported first.

This is **model-authored, not independently human verified**. A small
model can make mistakes in labels or fabricate ambiguous questions;
format validation cannot establish entailment or independence. Only after
an actual run can the corpus be opened for manual review and debugging;
then it is no longer unseen. Do not change the acceptance target or count
it as native/independent gate merely because numbers are favorable.
A separate external reviewer prompt is available in
`DOT_REVIEWER_PROMPT_RU.md`. No real data, paid APIs, or account required.

A unit probe verifies a complete staged output and a failed group leaving
a partial checkpoint rather than a supposedly complete corpus. Actual
new model-author experiment started for exact candidate
`c9b5e043eb22c2f8161fd6c6a74573b7f11b5e52`; no result or acceptance yet.

## Actual first author run rejected before scoring

Pinned Qwen 4B completed all five JSON batches: 30 facts (181.32 s),
12 singles (211.04 s), 8 compounds (123.13 s), 10 missing (102.00 s),
10 unseen (80.14 s), total 697.63 s. Every block passed local shape
validation. Complete cross-group reviewer validation then **rejected**
`duplicate question`: 35 unique questions among 40. Five duplicate
clusters assigned the same wording contradictory positive vs negative
labels (four single/missing, one single/unseen). This was detected using
normalized question keys and group indices only, without viewing source
texts, questions or expected evidence. No final dataset file or retrieval
score was produced. Original private partial preserved outside the
repository; no editing labels, deleting cases, or silently repairing a
contradictory benchmark to fabricate a pass. The local author cannot
serve as adequate independent reviewer in this setup. An independent
external synthetic author with cross-corpus label checking is needed.
