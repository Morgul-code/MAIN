# MAIN independent branch · release readiness

2026-12-25. This branch is a synthetic-data local alpha, **not approved for
personal data, real external operations, or M4**. Branch is separate
from main. Latest completed native run as of this report:
[51777099489](https://github.com/Morgul-code/MAIN/actions/runs/51777099489),
commit 043d351ff84c28a5a1c3a38a45dfa1fe42547af8 (second attempt, job 160073744260).

## Verified technical advances

- 246 tests in 53 suites, no failures (one opt-in live test skipped in the normal run), vs baseline 159 tests/4 failures, same native
  macOS/Swift 6.4.2 toolchain. Signed build, independent process creation
  and restart with synthetic state passed; no physical MacBook test.
- Retrieval: deterministic Russian inflection, subject/predicate/typed
  value checks, atomic alias packing, overload clarification, safe
  source inspection. Three open synthetic development corpora:
  176/178 exact, 143/145 relevant records, 68/68 correctly empty, no false
  rows. Pinned real local embedding; these are not independent acceptance.
- Independent arithmetic oracle matched Planner.place in 250 varied
  synthetic cases. Read-only conversational calculations now share travel,
  buffer and active-block constraints with the actual validator.
- Exact read-only card lookup in actual app, no generator. Dependency graph
  handles cycles, stale/queued/revoked parents and 512-node shared DAG (9 ms
  on CI Mac); pending deletion suspends personalization.
- Local operation status, source permission/revocation, oversize backup
  recovery and explicit omitted plan items tested on native Mac runner.
- Clarification candidates shown locally (no generation), source opening and
  cloud-session revocation tests passed. An independent reviewer-run harness
  is available: [instructions](DOT_INDEPENDENT_REVIEW.md). Actual 12/12 opened
  native format smoke passes, not independent evidence.
- Three experimental verification methods investigated: OCC-RAG-2B exceeded
  70s deadline on first CPU query (accuracy unmeasured); Qwen3 1.7B partial
  evidence-selection experiment, multilingual cross-encoder ranking
  36 × 4 pairs. None established practical, safe, independently verified entailment.

The model-assisted 40-case opened Linux diagnostic improved correct-empty
70% → 95% while retaining 71.43% recall; native historical recall decreased
because two expected causal answers are not explicitly stated in the facts.
The previous third set had 48/48; cbd7012 introduced one inflection
regression (lecture case ending), 47/48. This was fixed in 22c9f04 with
48/48 actual Linux hybrid and 48/48 native on 043d351. See [free review report](DOT_FREE_REVIEW_REPORT.md). Keep both metrics;
do not infer independent acceptance from test count.

The [embedding recovery](DOT_EMBEDDING_RECOVERY.md) change is now verified
on native Mac: 7/7 in the explicitly enabled live suite,
EMBEDDING_RECOVERY_NATIVE_OK; existing overflow and permission protections pass.
A further [payload-safety correction](DOT_PAYLOAD_SAFETY.md) avoids sending
incomplete selected records to the generator. The revised packing assertion
and native Dialogue pass in run 51770778522.

The two native attempts for 71dabf8 ([run 51758417069](https://github.com/Morgul-code/MAIN/actions/runs/51758417069))
both ended before runner allocation (jobs 160007610607 and 160019526764).
No build, tests or native inference from those attempts are claimed.
The latest candidate adds [local search coverage](DOT_SEARCH_COVERAGE.md)
and [explicit unconfirmed-memory handling](DOT_EXPLICIT_RECALL.md).
Offline production-dialogue regression passed 5/5, including the
corrected source-card count assertion and new no-result guard.
Combined candidate 9df270dd8bc62241236cd96c6745a293cf813e6e
([run 51766055451](https://github.com/Morgul-code/MAIN/actions/runs/51766055451))
did allocate a native Mac. The signed release build and two-process restart
passed, including the actual Client explicit recall with no model/write.
The native test runner reported 239 tests / 52 suites, one failed assertion
and one opt-in live test skipped: the old ContextTests packing assertion
expected four silently truncated 600-character records. The new safety
contract intentionally returns complete local source cards instead. The
test is replaced by two checks, preserving the four-record budget for
short complete JSON and requiring no generator payload for long rows.
All five native dialogue tests, scripted embedding recovery and
MemorySearchTests passed; SwiftUI built. The real isolated model/historical
step was gated off by that one failed assertion, so no new native retrieval
metrics or all-green claim from that run. Subsequently cbd7012 passed
all native test, build/restart and embedding steps in run 51770778522. [Developer matrix](DOT_METAMORPHIC_MEMORY.md): frozen 160 lexical probes,
136/160 baseline and 157/160 after general typed corrections; 48/48
mandatory permission checks unchanged, all 100 previous lexical cases
unchanged. 51/51 portable tests passed. This is not a native or independent
acceptance result. The corrected packing test verifies the original budget
and the new no-truncation behavior.

[Stage diagnosis](DOT_RETRIEVAL_STAGES.md) using the actual pinned local
model reports historical portable recall 62/90 → 69/90, seven recovered,
after fixing independent clause boundaries; positive precision 87.34%,
overall 74.19%, 22/36 correctly empty. Third development corpus 48/48
again. Synthetic-only trace identifies 88/90 in the wider candidate
union; it is not acceptance. 53 portable lexical tests passed. Native 043d351 confirms 70/108 exact,
69/90 recall, 69/79 positive precision, 69/94 overall precision,
21/36 empty; three development sets 176/178 exact, 143/145 recall,
68/68 empty, zero false rows, 12/12 format smoke. Native live overflow
7/7 (3.954s), signed bundle and two-process restart passed. The prior cbd7012 native run
produced 63/108 exact, 62/90 recall, 62/70 positive precision,
62/85 overall precision, 21/36 empty; three development sets 175/178
exact, 142/145 recall, 68/68 empty, no false rows, 12/12 format smoke.




## Quality gates

| Gate | Actual state | Next validation |
|---|---|---|
| M3.3 frozen historical retrieval | FAIL: 87.34% positive precision, 76.67% recall, 58.33% correct empty; overall precision 73.40% | Preserve corpus and its scoring. Investigate broader evidence architecture; do not lower target or optimize for known labels. |
| New independent unseen retrieval | NOT RUN | Freeze candidate commit, have a separate human reviewer or separately authorized evaluator author/verify synthetic records and queries; preserve manifest hashes before scoring. Include compound, roles/ownership, contradictory and unknown values, paraphrases, missing data, hypothetical/obsolete information. |
| Trustworthy action/status | Synthetic PASS for tested operations | Recheck actual UI, user comprehension, and external receipts before real services. |
| Character, planning, usefulness | Planner oracle and typed flows PASS | Owner playtest with synthetic profile and realistic longer dialogues; model response quality is not covered by algorithm tests. |
| Privacy and recovery | Synthetic tested; no security certification | Independent freshness anchor for deletion across whole-disk rollback, lost-device/recovery protocol, physical Mac permissions/keychain, backup and restart faults. |
| Real accounts and external services | NOT RETESTED on independent branch | Separate explicit permission for account tests; scope/identity switching, long sessions, revocation, actual provider errors. No paid calls or real data without approval. |
| Physical macOS device; remote server/client | NOT RUN on owner's hardware | Test signed build on test profile, sleep/wake, system permissions, two devices, loss of network, latency, recovery. Agree deployment budget separately. |
| M4 and later | BLOCKED | No transition based solely on CI success. |

## Reproducible evaluation without contaminating acceptance

1. Fix and publish candidate commit and exact model digests, including
   tokenizer/runtime version; keep the evaluation data and labels off the
   developer's working tree until the protocol is frozen.
2. Use multiple invented profiles and independently verified labels,
   with positive, compound and missing/unseen cases. Establish how to
   treat legitimately ambiguous queries before execution. Preserve the
   historical gates (positive precision >=85%, recall >=90%,
   correct empty >=90%) and separately require overall precision >=85%.
3. Run real native hybrid retrieval using the pinned models; count complete
   predictions, measure latency, record evidence IDs and clarification
   state. Do not equate clarification with correct empty. Publish aggregate
   metrics and independent annotation notes; use any opened data only as a
   regression thereafter.
4. If the gate is unmet, no release claim. Use direct explicit card lookup
   or deterministic structured calculations for bounded user workflows;
   test their independent contracts. Do not treat successful direct lookup
   as a substitute for natural-language search acceptance.

The independent branch can be a useful synthetic testing build before these
gates close. Actual personal data/real accounts/hosting are separate owner
decisions. Do not merge main, deploy, or enable operations based on this report.

## Reproduce the synthetic build independently

On a Mac with the same tested Xcode 27.2 / Swift 6.4.2 toolchain, use a
separate checkout rather than switching an existing working tree:

```sh
git clone --branch dot/m33-independent --single-branch https://github.com/Morgul-code/MAIN.git MAIN-independent
cd MAIN-independent
git rev-parse HEAD
python3 -B scripts/check_privacy.py
scripts/test.sh --no-parallel
scripts/build.sh
scripts/check_restart.sh
```

Record the exact checkout commit. The last three commands use local tests
and a synthetic two-process profile; they do not require a cloud model
account or paid API. The CI runner additionally uses pinned EmbeddingGemma
for the isolated hybrid experiment. Do not copy in another checkout's
private directory or personal profile; do not authorize actual services.
No result from the supplied synthetic runner proves the owner's own
MacBook installation, battery/latency, security or production readiness.

## Handoff state

All bounded native technical regressions above succeeded. The branch can be used to test a synthetic profile, but **do not merge or enter production**. The principal failed acceptance metrics remain recall 76.67% vs 90% and correct empty 58.33% vs 90%, with 73.40% overall precision vs 85%. Independent closed questions, actual physical device, real account authorization and independent deletion freshness anchor remain necessary. None of the failed experimental models are deployed. MAIN is not ready for unrestricted daily personal use.

New candidate: [Qwen proposal replay and typed answerability](DOT_COMPACT_PROPOSAL_REPLAY.md).
All 61 portable Swift tests, original 100 lexical cases and the opened
160/160 variation matrix pass. In the 24-question compact diagnostic,
full lexical precision increased from 59.09% at the intermediate
candidate to 92.86%, with correct empty 5/11 to 11/11 and unchanged
13/17 recall. Actual Qwen proposals alone had two wrong selections;
filtering them with current rules removed those two but achieved only
13/17 recall. No production model integration or fresh independent
acceptance. Native confirmation of the new code is pending.

A further independent candidate extends [explicit function binding](DOT_FUNCTION_BINDING.md)
and [historical Qwen candidate analysis](DOT_HISTORICAL_CANDIDATE_FUSION.md):
the model plus native candidate discovery reaches 81/90 (90%) but only
64.29% overall precision and 19/36 correct empty. This is unverified
candidate coverage, **not** accepted retrieval. The original strict
rule supplement adds no record. Candidate path remains synthetic
and model proposals remain outside production. 64 portable tests,
100 legacy lexical questions, 160/160 variation probes pass;
final real hybrid/native validation pending.

[Individual disputed-pair verification](DOT_HISTORICAL_PAIR_ADJUDICATION.md)
is also complete: 18/20 labelled false Qwen extras were refused, but
only 6/12 relevant extras survived, with 2 false approvals despite
literal matching quotes. Not accepted as evidence authority. A
[structured claim architecture proposal](DOT_M33_CLAIM_ARCHITECTURE_PROPOSAL.md)
outlines the next implementation and optional independently authorized
synthetic adjudication. No expense has been incurred.

Latest portable actual model run on c078202: [all four metrics](DOT_C078_PORTABLE_HYBRID.json).
Three opened developer corpora 178/178 exact (145/145 relevant,
68/68 correct empty, zero false); historical 71/108 exact, 69/90
recall, 69/93 overall precision, 22/36 empty unchanged. Native
f8946ea completed: 254 tests/53 suites, live model 7/7, signed bundle
and restart successful. Native opened corpora 173/178 (five known
misses corrected on c078202); historical still 69/90 and 21/36 empty.
Latest production candidate awaits its own native check. Improved opened regressions
do not establish a fresh independent acceptance gate.

Current production-search candidate confirmed natively on c078-equivalent
commit 5b59bf2: [run 51788273600](https://github.com/Morgul-code/MAIN/actions/runs/51788273600).
257 unit/regression tests in 53 suites passed; 160/160 opened lexical
matrix, signed MAIN.app and restart, separate real embedding recovery
7/7. **178/178 opened native hybrid questions exact**, 145/145 relevant,
68/68 correct empty, zero false. Historical remains 69/90 recall, 21/36
empty, 69/94 overall precision. Actual native and portable opened metrics
agree; they are not independent acceptance. The experimental [claim view](DOT_CLAIM_SHADOW.md)
remains outside the production path (69 portable tests, only one correct
shadow proof across opened developer corpora, five additional native
shadow tests pending). [Larger Qwen](DOT_HISTORICAL_PAIR_ADJUDICATION_9B.md)
performed worse than 4B, and [extractive QA](DOT_EXTRACTIVE_QA.md) is
much faster but also insufficient as evidence authority. No paid
requests or data disclosure. Fresh independent reviewer route now works
in both native and portable formats; [review prompt](DOT_REVIEWER_PROMPT_RU.md)
can be used externally without supplying code or personal information.

## External synthetic review and literal property assertions

The subsequent source-claim shadow candidate `c9b5e043eb22c2f8161fd6c6a74573b7f11b5e52`
passed native [run 51791075535](https://github.com/Morgul-code/MAIN/actions/runs/51791075535),
job 160118505383: 262 tests in 54 suites, signed release, restart and
isolated real model recovery. All three opened developer corpora stayed
178/178 exact, 145/145 relevant, 68/68 empty; historical unchanged
69/90 recall, 21/36 empty and 69/94 overall precision.

An external model authored a new 50-fact, 80-question synthetic dataset
outside the repository; the owner ran the exact frozen candidate natively
with local Ollama 0.40.25 and EmbeddingGemma:300m, then supplied the
two artifacts privately. The dataset SHA256 and all 80 prediction-based
aggregates were independently recomputed from the supplied files. Results:
59/64 relevant (92.19%), 59/59 positive precision (100%), 59/63 overall
precision (93.65%), 26/30 correct empties (86.67%), 72/80 exact. Three
numeric thresholds passed; the empty gate **did not pass**. All four
false rows were in known-topic / missing-property questions; all 15
unseen questions abstained. Runner independence flag remains false;
model-authored labels are not certified independent human labels.
The supplied corpus is now opened for diagnosis; no original questions,
records, or result file are committed to this public repository.

The four false positives point to general assertion types: choice versus
intention, size versus payment, purchase venue versus date/payment,
cardinal quantity of a particular unit/container versus an unrelated
number. The next candidate introduces literal-statement-only proof for
those typed slots, with distinct synthetic regression cases; new proof
cannot rely on a topic tag. It also retains the separately verified
portable local candidate browser. **Native tests and actual external
regression replay are pending**, not a preclaimed gate pass.
The cloud computer could not be attached for the preliminary run, so
the public standard native CI is the next actual compilation/test.
A fresh, independently checked unseen corpus is required after changes.
Historical gate and physical-user-data readiness remain unpassed.

### Open regression replay after typed-slot fixes (25 December)

Native run [51796811586](https://github.com/Morgul-code/MAIN/actions/runs/51796811586)
compiled and signed the app but found two assertions in the size-slot test
failed because a genitive ownership adjective was treated as a second subject.
The possessive normalization correction, commit `01273e3`, passed all 76
portable tests and the latest native unit suite; full native CI is pending.
The restored isolated cloud runtime reproduced the original external review
exactly (59/64 relevant, 59/63 overall, 26/30 empty, 72/80 exact) on its
original frozen candidate. Replaying the same opened corpus on `01273e3`
removed all four false rows but lost one true row: 58/64 relevant, 30/30
empty, 75/80 exact. The extra rejection was caused by the old unbounded
kinship-word prefix guard treating an ordinary object noun as a relative.
Restricting those prefixes to actual inflected kinship nouns retained the
other-person guard and passed 77/77 portable tests. An exact clean-tree
replay with the same pinned local model recovered that one row: **59/64
relevant (92.19%), 59/59 precision (100%), 30/30 correctly empty (100%),
76/80 exact**, no false rows, identical true-row set to the original.
Only the candidate identifier was updated in a separate private copy of
the original corpus; its original SHA and labels were preserved.
Historical portable 69/90 recall, 69/79 positive precision, 69/93 overall,
22/36 empty; first-person developer 72/72 exact, 65/65 relevant, 24/24
empty. No historical gate pass claimed. The reopened external regression
passes the numeric thresholds but is NOT a fresh independent review or
native acceptance. No private dataset or result is committed.

### Second external review and native compound candidate (25 December)

Frozen candidate `b9c1bfd` was evaluated natively by an external synthetic
reviewer on 50 records and 80 distinct questions. Verified exact SHA256
`2ccc31145bcfcf8c559fa657f730e6b9d6be6db67a8c0de684b2966081f08e29`,
zero exact record/question overlap with the earlier private test. The
owner supplied both artifacts privately after scoring. Recomputed all
predictions: 57/64 relevant (89.06%), 57/59 positive precision, 57/60
overall precision (95%), 29/30 correct empty, 73/80 exact. Gate false.
36/36 single questions, 8/14 compound, 15/15 missing, 14/15 unseen.
Independent label authorship is not certified by the runner. Both sets
are now opened regressions; no raw private records or labels are committed.

A separate portable development candidate achieved 60/64 (93.75%),
60/62 overall (96.77%), 29/30 empty on the second opened set, and 62/64
(96.875%), 62/62 precision, 30/30 empty on the first. All 178 developer
questions were exact; historical 69/90 and 23/36 correct empty. Later
isolated source changes added conservative recipient, same-owner
referent, explicit purchase and club-support proof. 91/91 portable
unit tests passed; the subsequent full private replay could not be
collected because the cloud environment failed to attach. Those final
private metrics are unknown, not claimed.

Native run [51814757223](https://github.com/Morgul-code/MAIN/actions/runs/51814757223)
on `6703f15` finished successfully: 286 tests in 55 suites, seven real
embedding recovery tests, signed bundle and synthetic restart. Known
development corpora 178/178 exact, 145/145 relevant, 68/68 empty; opened
format smoke 12/12. Historical native 69/90 relevant (76.67%),
69/79 positive precision (87.34%), 69/93 overall precision (74.19%),
22/36 correct empty (61.11%), 71/108 exact. Original baseline on the
same runner: four failures in 159 tests. Still **not accepted** for M3.3.

Next experiment: explicit owner/action/domain evidence for generic
activity questions. The proof may identify a unique source in the
whole authorized scope even without shared lexical nouns. Four bounded
activity families cover actual food preparation for an owned animal,
research documentation, literary illustration creation, and learning
a defensive sport skill. Topical similarity, mere observation,
purchases, third-person actions, hypothetical claims, tags and
hypotheses must not establish these claims. Native and historical
results remain pending for this experiment. Historical disputed labels
remain intact; a separately independent adjudication is required, not
retuning the labels or suppressing the owner-versus-assistant guard.

### Restored reproducible local evaluations and scope proof (25 December)

The cloud computer was reset; the public Swift 6.4.2 release signature,
Ollama 0.40.25 archive SHA, and pinned EmbeddingGemma:300m manifest and
all weight layers were verified again. Original external corpora were
reconstructed privately and their immutable SHA256 values checked. On the
exact clean native-verified candidate `6703f15`, only the candidate field
was changed in private regression copies. Actual Linux replays (all 80
predictions independently rescored): first set 64/64 relevant, 64/64
precision, 30/30 correctly empty, 80/80 exact; second set 62/64 relevant
(96.88%), 62/63 overall/positive precision (98.41%), 30/30 correctly empty,
78/80 exact. Both numerical thresholds pass, but **native acceptance and
fresh independent gate remain false**. No raw external sources or results
are published. Native `6703f15` had already passed 286 tests, signed bundle,
restart, seven real-model tests and all 178 development regression questions.

The explicit activity proof experiment `97d993d` passed 96/96 isolated
portable tests. Real pinned-model historical diagnostic: 77/90 relevant
(85.56%), 77/83 positive precision, 77/96 overall precision (80.21%),
23/36 correct empty, 80/108 exact. All 178 developer questions stayed exact.
Eight formerly missed necessary records were recovered without losing
previous correct records. Native CI was cancelled before allocation; one
bounded rerun is still pending. No new native pass is claimed.

The next scoped-activity/local-context candidate was tested as exact clean
local commit `70778dd7d2c927dc5975e4f97c1ace8653bc3ab6`. The code introduces
literal subject/action proof for caretaking, learning, event participation,
viewing, appearance, preservation, speaking and denied storage; preserves
relative/content clauses and distinguishes required field/post-event scope.
Generic non-personal material advice does not attach personal memory.
Actual 101/101 portable tests, privacy/diff checks, real pinned-model
results:

| Opened set | Relevant | Overall precision | Correct empty | Exact |
|---|---:|---:|---:|---:|
| Original 108 historical | 77/90 (85.56%) | 77/80 (96.25%) | 35/36 (97.22%) | 93/108 |
| First-person development | 65/65 | 100% | 24/24 | 72/72 |
| Second development | 44/44 | 100% | 24/24 | 58/58 |
| Third development | 36/36 | 100% | 20/20 | 48/48 |
| External opened first | 64/64 | 100% | 30/30 | 80/80 |
| External opened second | 62/64 | 62/63 (98.41%) | 30/30 | 78/80 |

Historical positive precision 77/79 (97.47%). Compared with the prior
activity candidate: all 77 true records retained, 12 additional correct
empty decisions, no known-developer/external regression. Four historical
necessary records still needed to meet 81/90; original labels remain
unchanged. Several remaining mismatches ask for a reason, time, venue,
negative action, or relationship not actually asserted in the expected
source. Some second-person questions also conflict with the live assistant
versus owner distinction. These are candidates for independent adjudication,
not an excuse to edit labels or silently weaken proof. An unlabeled copy of
the public historical corpus has been prepared separately for independent
review, with original source SHA and no old IDs/predictions. No acceptance
or readiness claim until fresh independently reviewed native evaluation and
an explicit decision on the historical audit.

### Protective-object cause: two more historical records

With verified local Swift/Ollama/EmbeddingGemma reinstalled after another
cloud reset, the narrow protective-object-avoidance proof distinguishes
an explicit stated hazard from identifying an unbound pronoun. The source
must contain actual first-person object restriction, the same grammatical
recipient role, and a literal stated risk. No target identity is inferred;
third-person actions, unrelated recipients, plans and unstated causes are
rejected. The initial hypothesis made no historical improvement; the
transitive-object pronoun in an explicit hazard required a general grammar
correction, covered by an independent synthetic unit case. The corrected
clean local source candidate `3a8e5bef32732a1ae435851cc41c494069d73b49`
passed 102/102 isolated portable tests and privacy/diff checks. Actual
pinned-model results on all known synthetic datasets:

| Opened set | Relevant | Overall precision | Correct empty | Exact |
|---|---:|---:|---:|---:|
| Original 108 historical | 79/90 (87.78%) | 79/82 (96.34%) | 35/36 (97.22%) | 95/108 |
| Three development corpora | 145/145 | 100% | 68/68 | 178/178 |
| External opened first | 64/64 | 100% | 30/30 | 80/80 |
| External opened second | 62/64 (96.88%) | 62/63 (98.41%) | 30/30 | 78/80 |

Historical positive precision is 79/81 (97.53%). Two necessary records
recovered, no prior true record lost, no new false row. Two more are needed
to reach the original 81/90 recall target. All other reported numerical
thresholds pass on these reopened portable sets, but this is neither native
acceptance nor fresh independently verified evaluation. The remaining 11
historical missing expected references involve potentially unsupported
qualifiers (cause, time, venue, omitted negative restriction, or owner vs
assistant identity); they warrant independent adjudication. The original
corpus, labels, score and threshold remain unchanged. No readiness or M4
approval asserted.
