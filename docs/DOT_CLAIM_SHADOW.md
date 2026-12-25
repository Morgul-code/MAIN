# Source-backed claim view: experimental shadow only

This is the first executable implementation of the claim architecture
proposal, not a new production retrieval mechanism. The view is rebuilt
from current local authorized fact records only. It retains owner, record
ID, revision, exact original UTF-16 source range and quote, literal subject
and value, relation, actor, polarity, actuality and temporal class. It
supports a small grammar for explicit storage, mass, paid price, and
function/identity. Parsed plans and negative storage assertions cannot
become positive evidence. Direct lookup requires the exact ordered
inflection key; no semantic score, topic metadata, or untyped synonym
match supplies a fact. Different literal values or a negated same value
produce conflict. Function-to-storage proof requires both explicit edges.
Live revalidation recomputes over the full authorized scope and rejects
stale revision, revocation, deletion or a newly conflicting source. No
schema migration, provider call, new authorization, or production use.

## Actual tests and coverage

The five synthetic unit cases exercise exact original span and actor,
real mass versus payment and storage, negation and intention, one-source
and two-source conflict, expiry, grants, duplicate IDs, mixed owners and
revalidation. Forged values and incomplete or competing identity links are also refused. Full portable suite 69 tests across 12 suites; legacy
100 lexical cases 86/86 records, 20/20 empty; 160/160 opened matrix.
Native verification of this experimental source not yet run.

The `scripts/dot_claim_shadow.py --disable-sandbox` diagnostic compiles
actual Swift extraction and runs query-only across the four already
opened corpora; scoring is performed afterward. See exact raw statuses
and frozen corpus hashes in `DOT_CLAIM_SHADOW.json`.

| Corpus | Extracted claims | Unsupported questions | Explicit absent | Proofs | Correct proof rows | False proof rows |
|---|---:|---:|---:|---:|---:|---:|
| Historical | 0 | 108 | 0 | 0 | 0 | 0 |
| First-person | 2 | 69 | 2 | 1 | 1 | 0 |
| Second | 6 | 56 | 2 | 0 | 0 | 0 |
| Third | 2 | 48 | 0 | 0 | 0 | 0 |

Only one real answer is verified across these corpora. One of four
explicit absences actually has a labelled answer. **Unsupported is not
correct empty**, and no unsupported case is credited. The coverage is
far too low to replace the current ranker. The old corpus largely uses
second-person queries; do not broaden them into the owner/assistant role
ambiguity just to score a benchmark. The existing production route
remains unchanged. The shadow is useful as a mechanically checkable
contract for future model-proposed assertions and owner-confirmed
structured memory, not as evidence that M3.3 improved.

## Remaining hard problems

Natural utterances, implied grammatical subjects, aliases and semantic
paraphrases remain unparsed. Stem collisions, negation and qualification
across sentences, explicitly historical context, numeric unit conversion,
and same-value paraphrases remain limited. The shadow cannot prove that
unparsed text does not contradict a parsed claim. Conflicts across the
recognized grammar are handled; unparsed claims are not complete evidence.
Keep it experimental, not in generator context. A stronger local model
must still prove useful on frozen synthetic tests; literal quote matching
alone remains insufficient. Independent fresh evaluation is outstanding.
