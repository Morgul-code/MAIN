# Wider discovery, narrow direct evidence admission

The preceding stage audit (22c9f04) measured 88/90 historical wanted
records in the union of up to 20 text and 20 embedding candidates,
but only 69/90 returned. More discovery is useful only if a candidate
can subsequently be verified. The standalone NLI model was tested
and rejected; see [NLI probe](DOT_NLI_REPORT.md).

## Candidate mechanism

Lexical discovery already examines all permitted rows. The new bounded
semantic discovery window uses at most 20 highest validated similarities
from the same authorized scope. The original relevance and evidence
path retains its behavior. Candidates outside its relevance decision
can become a **direct fallback** only if:
- selected from the bounded semantic window;
- eligible factual record, with explicit typed relation, nonempty subject,
  and every required subject token present in the record's actual text;
- all original requirements/numeric/date filters and same-assertion
  evidence verification pass.

Fallback is used only when the ordinary and alias paths cannot produce
a supported answer. More than one direct fallback is not selected.
A second direct proof anywhere in the authorized scope (even outside the
20-row window) blocks fallback rather than silently choosing between
potentially conflicting facts. Untyped topical similarity, metadata-only
subject, unavailable or revoked rows, wrong object and missing value
never qualify. No changes to final four-row cap, evidence payload,
permissions, generator, or frozen scoring thresholds.

The existing stage diagnostic logs the separate direct-fallback indices
only from its disposable synthetic ranker. No production telemetry added.

## Reproduced regression

A question about the mass of a synthetic backpack, with the direct
800-gram source scored weakly by vectors and unrelated topical distractors
scored highly, returned no result on 22c9f04 (one new test assertion
failure). The widened proof-gated fallback recovers exactly the correct
row. The same test checks no result for absent or revoked evidence, no
expansion outside the 20-row window, ambiguity among direct proofs, and
ordinary lexical operation. Scripted scores are not real model evidence.

Signed Swift 6.4.2 portable diagnostic: 54/54 tests in 11 suites; 100
existing lexical queries unchanged, 86/86 correct record IDs and 20/20
empty; frozen variation matrix unchanged 157/160, including 48 exact
permission/owner empties. Three stage-scorer tests passed. A real pinned
local-model run is underway; no new native or independent acceptance
claim. The remaining broad paraphrase/role and abstention problems are
separate. A verified direct fallback is not proof of arbitrary natural
language entailment.

## Actual pinned local-model confirmation

Both strict query-only real hybrid suites completed. Historical remains
71/108 exact, 69/90 recall (76.67%), 69/79 positive precision (87.34%),
69/93 overall precision (74.19%), 14 false rows, 22/36 correct empty.
Third development set remains 48/48 exact, 36/36 relevant, 20/20 empty.
No historical expected row entered the new direct fallback (trace
coverage zero), so do not claim a historical recall gain. The synthetic
weak-vector case demonstrates actual improvement for an explicit typed
fact; the broader remaining paraphrases require a better verifier.

## Why a wider window alone cannot be the acceptance gate

A direct source audit of the frozen historical corpus has additional
annotation ambiguity. Under the corpus's implied interpretation of
second-person questions as questions about the record owner, case 27
asks about cleaning glass fragments after a celebration; stored record
50 explicitly describes helping clean broken glass at Christmas. Case 60
asks why particular cabinets were chosen; record 19 explicitly says the
modular cabinets were bought to save space and simplify storage. Both
are labeled empty. Case 76 is a general advice question about protection
from the sun and record 26 describes that very experience; its intended
personal-memory relevance is ambiguous. Conversely the repeated vase
cause labels do not contain a stated cause. These are developer audit
observations, not relabeling or independent adjudication. Keep original
scores unchanged and obtain a fresh separately authored and reviewed
corpus with mutually clear owner roles and answerability rules.
