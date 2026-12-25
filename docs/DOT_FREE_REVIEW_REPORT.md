# Free-model review experiment (25 December 2026)

Owner authorized free models only. No paid calls, credentials, subscription,
personal records or external publication of the test corpus. Frozen candidate
5c66fc2ac66fb3bc1cf3524ea551558486c93946 (216 native tests previously passed).

## Actual availability

- Official OpenCode catalog listed DeepSeek V4.1 Flash 1214 Free at zero
  token price. The anonymous API availability test returned HTTP 429
  `FreeUsageLimitError`. The officially supported OpenCode CLI 1.19.6,
  isolated with no credentials, exact free model and tools denied, also
  reported the same free-limit error. No paid fallback, no further retries.
- Local Qwen3.5:4b-q4_K_M (Apache 2.0, [publisher](https://huggingface.co/Qwen/Qwen3.5-4B),
  [Ollama catalog](https://ollama.com/library/qwen3.5:4b-q4_K_M)),
  manifest SHA256
  d8b0f5e9760cd1682034f292d7ef72ec46f432149be0df7574bf2d6e92e38c04,
  all layers verified, genuine Ollama 0.40.25 CPU only. Full corpus authoring
  timed out at 420 seconds in first block: 210 generated tokens, ~0.6
  tokens/s. No complete generated dataset.
- Compact independent **annotation**, not authoring: freeze 32 invented
  facts/40 questions before running Qwen. No algorithm, code, existing
  corpus, expected IDs or retrieval scores passed to Qwen. Four batches
  returned valid index lists, 81.1, 58.0, 53.6 and 50.0 seconds each.
  Input SHA256 45023bc9997fb4bfc6cca0b8edf861172c41e232f6a4f6acd85a1ef7bb7baf17.
  Initial raw-label SHA256
  5d2328aae925e9bdf9536c5847d76f44f71f2ff7a6aeac737f02ea11c34704d2.

## Annotation audit

The private dataset validator refused the model output because one single
question cited two rows. On developer review, 38/40 labels were correct:
one compound question cited a wrong object's storage information, and one
single question cited an unrelated other person's action in addition to
the correct owner action. All 20 questions without recorded answers were
correctly labeled empty. The raw output is preserved; only those two
label errors were corrected **before** running retrieval. Corrected corpus
SHA256 8ecfc1090b089f0cb58cb30422921668da1d6c656455cc8f1460cff2643f6ddc.
Since a developer authored the questions and audited labels, treat this
as an opened diagnostic, **not independent acceptance**.

## Actual retrieval on frozen candidate

Real pinned EmbeddingGemma:300m and Ollama 0.40.25 using original Swift
ranker/MemorySearch with Linux scalar and loopback HTTP adapters.
Only queries/facts staged into Swift; labels scored separately.

| Metric | Actual |
|---|---:|
| Exact questions | 27/40 (67.5%) |
| Relevant recall | 20/28 (71.43%) |
| Positive precision | 20/21 (95.24%) |
| Overall precision | 20/27 (74.07%) |
| Correct empty | 14/20 (70%) |
| Topic missing / completely unseen | 4/10, 10/10 |
| Median latency | 472 ms/query on Linux |

Failed cases include missing explicit reasons, length/price/earnings,
count belonging to another person, and compound questions with implicit
paraphrased attributes. The frozen candidate does not satisfy the gate.
No personal profile or external account was opened.

The local annotation model is suitable for inexpensive *assistance*
checking synthetic labels, not sole approval of ground truth. The official
free hosted model is currently inaccessible from the tested environment;
its public catalog listing is not a guarantee of available quota.

## Generalized follow-up fix

Without adjusting labels, ranking thresholds, or owner-versus-assistant
preference guards, add typed evidence for explicit cause questions,
physical dimensions, earnings/payment, and owner-specific object counts.
Numeric count must be associated with the requested noun; unrelated
quantity or another person's possessions are not evidence. An explicitly
different actor's action does not answer an owner's action question.
Purpose ("зачем") remains separate; it is not forced into cause markers.

Five new pure regression tests use unrelated objects/subjects and require
both missing-value refusal and positive evidence. Original frozen candidate
failed eight assertions; the revised implementation passes 38/38 portable
tests across nine suites using signed Swift 6.4.2, with previous 100
lexical queries unchanged (86/86 correct records, 20/20 empty).
Native verification completed at source commit (see below).

## Opened regression after the fix

At c3603c16cfa8d65c43daded627cc174ccc7ed232 the same corrected
40-case **opened** diagnostic now gives 32/40 exact (previous 27/40),
20/28 recall (unchanged), 20/21 positive precision (unchanged),
20/23 overall precision (86.96%, up from 74.07%) and 19/20 correct
empty (95%, up from 70%). Five of six false-empty refusals fixed;
remaining missing question selects two topically related but unsupported
rows. Missing group 9/10, unseen 10/10. Median 472 ms on Linux.
This is not a new independent corpus or native acceptance. Recall is
still far below 90%; retrieval must not be certified on this result.
## Native confirmation and regression

[Run 51743642197](https://github.com/Morgul-code/MAIN/actions/runs/51743642197)
at c3603c16 passed 221 tests / 51 suites, signed bundle and synthetic
restart, pinned local model and 12/12 opened format smoke. Historical
108-case benchmark: 63/108 exact, 62/90 recall (68.89%),
62/70 positive precision (88.57%), 62/85 overall precision (72.94%),
21/36 correctly empty (58.33%). Developer corpora: 175/178 exact,
142/145 recall, 68/68 empty; no false rows. Compared with prior native
run, two historical expected answers are missed after requiring a stated
cause: the underlying record says when/where an object was seen but
does not state why it was remembered. Preserve the frozen score and
do not restore unsupported causal inference merely to pass. One genuine
development regression was count with an inflected noun and adjective.
The 40-case diagnostic remains separate and opened; no independent
gate passed.

## Follow-up relation and inflection correction

Three generic failures are reproduced with unrelated synthetic items:
a named donor after the verb, an owner-specific count with an inflected
noun and modifier, and topical fallback instead of a stated transaction.
The predecessor failed seven assertions across the three tests.
The candidate binds the named donor to the same assertion, restricts
fleeting-vowel alternation to the count noun phrase, preserves its
modifiers, and requires buy/sell direction, tense and owner evidence.
It deliberately does not infer a past-tense actor from an arbitrary
third-person name. Unknown donors remain unknown.

Signed Swift 6.4.2 portable tests: 42/42 across nine suites, including
four actual retrieval scenarios (single and compound) and unchanged
100 legacy lexical questions (86/86 records, 20/20 empty).
Native verification completed at 2176802ee9d4483221f9b6807750a6b058c4d992
([run 51748309417](https://github.com/Morgul-code/MAIN/actions/runs/51748309417),
second attempt, job 159990080312): 225 tests / 51 suites passed, signed
application and synthetic process restart passed. Real isolated model
retrieval: 63/108 historical exact, 62/90 recall (68.89%), 62/70 positive
precision (88.57%), 62/85 overall precision (72.94%), 21/36 correctly
empty. Development: 176/178 exact, 143/145 recall, 68/68 empty, zero
false rows; third set 48/48. Opened review-format smoke 12/12.
Historical metrics unchanged; no independent acceptance and no changes
to thresholds or frozen corpora.
