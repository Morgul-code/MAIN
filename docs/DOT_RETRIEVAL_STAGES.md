# Stage-by-stage memory retrieval audit (25 December 2026)

Scope: frozen public synthetic historical corpus and third opened
development corpus, actual pinned EmbeddingGemma:300m and Ollama 0.40.25
on Linux Swift 6.4.2 (scalar dot and loopback transport adapter). This is
a diagnostic of retrieval, **not independent acceptance** or a native
macOS verdict. No user data, paid model or external inference.

## Method

The instrumented ranker is a disposable copy built only by the explicit
`--trace-stages` option in `scripts/dot_portable_hybrid.py`. Production
Swift has no stage telemetry, no trace files and no query text logging.
The harness checks exact insertion anchors, logs only indices in the
known synthetic fixture, and scores separately in Python. Three Python
tests check all loss categories, same-clause prefilter and malformed or
incomplete traces. The first run decoded only fact and query fields from
the known corpus; the revised adapter writes a strictly query-only input
file, excluding all expected IDs before execution. The stage recorder
itself neither changes ranking nor grants access.

Stages: raw original lexical/semantic/date union before slot/number/date
filters; actual candidates surviving filter and relevance; typed evidence
verification (measured separately from alias bypass); all possible group
rows; final pack; returned evidence. The top-20 lexical plus top-20
semantic union is an **oracle upper bound for candidate coverage**, not an
accepted answer or a production ranking change. Counts are over distinct
expected rows per question, unions across actual clauses. A missing row
is classified by its furthest reached stage. Prefilter classification
requires the raw hit and prefilter pass in the same clause.

## Actual diagnosis at cbd7012

All 108 historical predictions completed in 270.867 seconds including
embedding and instrumented retrieval. Final 64/108 exact, 62/90 recall
(68.89%), 62/70 positive precision (88.57%), 62/84 overall precision
(73.81%), 22/36 correct empty (61.11%). Historical acceptance fails.

| Stage | Expected relevant records visible |
|---|---:|
| Proposed wide top-20/text + top-20/vector union | 88/90 |
| Original raw union | 73/90 |
| Original actual candidates | 71/90 |
| Evidence verifier | 68/90 |
| Groups / packed / finally returned | 62/90 |

Missing 28 expected records: 15 not in original candidate union, 2 lost
in relevance gate, 3 rejected by evidence verification, 6 not selected
after passing evidence, 2 queries gated altogether. The latter are
second-person assistant-preference questions; do not remove their role
guard to score. Two of the rejected evidence labels ask why a vase was
remembered although the saved fact states where/when only. No lost rows
were attributable to the final four-source packing or payload clipping.
The stage counts establish where the loss occurred, not whether every
expected annotation is justified.

Exactly eight of the 18 annotated pair questions had only one clause.
Nine had two; one had three (possibly an embedded subordinate question).
Pair recall 21/36, single recall 41/54. A bigger final context budget
would not address this observed bottleneck.

Third opened development corpus: 47/48 exact, 35/36 recall, 35/35
precision, 20/20 empty. One genuine regression introduced in cbd7012:
the new event-predicate extraction used six-character prefixes and
included a Russian declension ending for a lecture, rejecting an
otherwise supported time. The later correction uses invariant known
event stems and tests another lecture and a commission meeting.

## Candidate change being evaluated

The query planner now separates explicitly coordinated pronoun-subject
and inverted yes/no questions following punctuation and a conjunction,
while preserving contrasts ("а не") and unpunctuated noun lists. The
new test uses unrelated musical/computer records and requires both
independent answers together. No ranking thresholds, permissions or
evidence budgets changed. All 53/53 portable lexical tests passed and
the original 100 lexical queries and opened 160-variation matrix
(157/160, 48/48 permission checks) stayed unchanged.

The second real, strictly query-only hybrid experiment completed all 108
historical and 48 third-corpus questions. Actual historical 71/108 exact,
69/90 recall (76.67%, +7 facts), 69/79 positive precision (87.34%),
69/93 overall precision (74.19%), 14 false rows unchanged in aggregate,
22/36 correct empty (61.11%) unchanged. The 108-case search took 206.718
seconds including instrumentation. Pair relevant-record recall improved
21/36 to 28/36; single recall stayed 41/54. Pair exact questions 3/18 to
10/18. All 18 pair questions now split into at least two clauses (16 into
two, one into three, one into four). The final pack still loses zero
grouped records.

Stage coverage: raw 77/90, candidate 76/90, proof 74/90, final 69/90,
wide union (up to 20 text + 20 vector per clause) 88/90. Remaining losses:
11 candidate union, 1 relevance gate, 2 evidence verification,
5 post-proof ranking, 2 query not eligible. The two evidence-verification
losses have the same questionable causal label noted above; no loosening.
Third development set restored to 48/48 exact, 36/36 relevant, 20/20 empty,
zero false rows. Its run took 66.740 seconds. The 160-probe matrix and 100
lexical queries stayed unchanged.

These are real portable-model results, not native or independent
acceptance. Positive precision remains above 85%, but overall precision,
negative refusal and recall still fail their gates. A wider candidate
pool must be paired with actual evidence validation; unconditionally
forwarding nearest records would raise false positives. Next verify
bounded expansion using explicit typed proof and separate local
entailment/answerability experiments where the current rule-based
verifier cannot support paraphrases.

Useful further model candidates for a **separate** offline verification
experiment (not evaluated or integrated here): [RuBERT-tiny bilingual
NLI](https://huggingface.co/cointegrated/rubert-tiny-bilingual-nli) for
explicit proposition entailment and [multilingual MiniLMv2
NLI](https://huggingface.co/onnx-community/multilingual-MiniLMv2-L6-mnli-xnli-ONNX).
NLI consumes premise/hypothesis, not an arbitrary unanswerable open
question. A verified conversion to a proposition would be necessary;
never count topical similarity alone as entailment. For extractive
QA, [XLM-RoBERTa large SQuAD2](https://huggingface.co/deepset/xlm-roberta-large-squad2)
is multilingual with no-answer training, but its Russian, yes/no and
short personal-record accuracy is unmeasured; memory/latency on owner
hardware would require an actual test.

## Native reproduction of the clause-planner candidate

[Native run 51777099489](https://github.com/Morgul-code/MAIN/actions/runs/51777099489)
on 043d351 (identical production code to 22c9) completed all steps on
its second free standard macOS attempt, job 160073744260. First attempt
was cancelled before allocation. 246 unit/regression tests in 53 suites
passed (one live opt-in skipped; separately actual live suite 7/7),
signed release bundle, synthetic app restart and isolated embedding
recovery passed. The frozen historical corpus scored 70/108 exact,
69/90 recall (76.67%), 69/79 positive precision (87.34%), 69/94 overall
precision (73.40%), 15 false rows on empty questions (25 false rows overall), 21/36 correct empty (58.33%).
The portable and native corpus metrics differ by one negative case;
no rounding or platform substitution. First development 72/72 exact,
second 56/58, third 48/48, totaling 176/178 exact, 143/145 relevant
records and 68/68 correct empty, zero false rows. Separate opened
review-format smoke 12/12. The historical gate and independent
acceptance remain unfulfilled.

## Native f8946ea reproduction (superseded code)

[Run 51783271512](https://github.com/Morgul-code/MAIN/actions/runs/51783271512),
job 160087438128 completed successfully. 254 tests in 53 suites passed;
separate actual isolated embedding suite 7/7 in 4.650 seconds, signed
MAIN.app and two-process restart confirmed. Historical unchanged:
70/108 exact, 69/90 recall, 69/79 positive precision, 69/94 overall
precision, 21/36 empty. The three opened corpora scored 71/72, 55/58,
47/48 (173/178, 140/145 relevant, 68/68 empty, zero false rows).
These five known misses were corrected on c078202 before this run
finished; its real portable hybrid reached 178/178. New native run
required on the latest production code. Opened review-format smoke
12/12 is not an independent review. Original baseline on same runner
159 tests yielded four issues. No M4 or production approval.

## Native c078 corrected candidate

[Run 51788273600](https://github.com/Morgul-code/MAIN/actions/runs/51788273600),
job 160103396722 at 5b59bf27b8d172484b76448219c544f25c6e153b (production
source c078202) finished successfully. 257 tests in 53 suites, 160/160
opened matrix (48 permission probes), signed release and synthetic
restart including explicit unconfirmed memory/no write. Separate real
isolated embedding recovery 7/7 in 3.917 seconds. All three opened
native hybrid corpora passed **178/178 exact**, 145/145 relevant, 68/68
correct empty, no false: first 72/72, second 58/58, third 48/48.
Opened review format smoke 12/12 (gate=false). Historical native
unchanged: 70/108 exact,69/90 recall,69/79 positive precision,69/94
overall precision,21/36 empty; 25 overall false rows. This corrects
all five opened misses in f8946ea, and reproduces the portable opened
result on actual macOS/Apple Silicon CI. Original baseline on the same
runner 159 tests with four issues; independent review still outstanding.
The historical gate is not passed, and physical owner device, personal
data and real services were not used.

## Native source-claim shadow candidate

[Run 51791075535](https://github.com/Morgul-code/MAIN/actions/runs/51791075535)
on c9b5e04 finished successfully on the bounded second attempt,
job 160118505383. First attempt was cancelled before allocation. 262
tests in 54 suites, signed release, synthetic restart and actual
isolated embedding tests passed. Historical 70/108 exact, 69/90 recall,
69/79 positive precision, 69/94 overall precision, 21/36 correct empty.
First developer 72/72 exact, second 58/58, third 48/48, total 178/178
exact,145/145 relevant,68/68 empty, zero false. The source-claim shadow
is not production admission. External private review later confirmed
59/64 relevant, 59/63 overall precision, 26/30 correct empty, with
gate=false. Original historical labels and acceptance threshold retained.
