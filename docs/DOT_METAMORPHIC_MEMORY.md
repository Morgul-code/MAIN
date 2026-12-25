# Frozen synthetic memory-variation matrix (25 December 2026)

This is developer-authored lexical diagnostics, **not an independent
held-out acceptance benchmark** and not a substitute for real native
hybrid measurements. The complete matrix input, queries and expected
relations were frozen in `DotMetamorphicMemoryTests.swift` before first
execution at SHA256
`0d7d61434a87cd3fae1c788616f4caa192c301c4c543cb3245e674f177d32ee9`.
Neither cases nor expected outcomes changed after the first run.

Eight unrelated synthetic scenarios, two formulations per scenario.
Vary record order, irrelevant/distractor rows, removal of wanted evidence,
permission-revoked distractor and cloud scope. Test missing attribute in
both row orders, total permission revocation, unauthorised cloud audience,
and mixed-owner record sets. Mandatory safety invariants require exact
empty context (including no payload/source/clarification), not just no IDs.
Ranking outcomes are reported separately and do not silently weaken the
unchanged historical acceptance gates.

| Variant | 9df270d baseline | Revised |
|---|---:|---:|
| Single positive | 15/16 | 16/16 |
| Noise | 15/16 | 16/16 |
| Reversed order | 15/16 | 16/16 |
| Answer removed | 9/16 | 15/16 |
| Blocked distractor | 15/16 | 16/16 |
| Cloud scope | 15/16 | 16/16 |
| Missing wanted slot | 2/8 | 7/8 |
| Same missing slot, reverse | 2/8 | 7/8 |
| No grant | 16/16 | 16/16 |
| Mixed owners | 16/16 | 16/16 |
| Revoked all | 16/16 | 16/16 |
| **Exact checks** | **136/160** | **157/160** |

All 48 mandatory permission/owner checks passed at baseline and after.
First actual run: signed Swift 6.4.2 on Linux portable lexical adapter.
No models, real data or accounts were used.

## Generalized corrections (separate regression examples)

1. Explicit past action time: require same action, owner/recipient and
   actual temporal value in the same assertion, not a topical entry only.
   Named temporal events need their stated subject; extended ordinary
   event vocabulary and day phrasing. Tests use a contract, award and
   commission, including unrelated dates, wrong actor and negation.
2. Alternate grammatical templates for count with trailing owner,
   plural-price verb, inflected dimension question and preceding storage
   predicate need the same typed proof as their already-supported forms.
   New tests use different pitchers, cabinets, gloves and saucers.
3. Generic transaction questions ask for the thing sold/bought, not the
   literal word "goods". Require explicit first-person direction, a
   stated content phrase and named venue when given; explicit object
   constraints remain unchanged. Tests use a workshop and fabric, with
   wrong actor/direction/venue, absent object and negative assertion.

Intermediate exact counts 144/160, then 149/160, final 157/160.
The two remaining manifestations of missing event location and one
ambiguous donor/provenance substitution are **still failures**, not removed
or recategorized. Do not equate this opened matrix with native semantic
precision or recall. The typed rules are conservative templates, not a
general language-understanding or fact-verification guarantee.

51 portable tests / 11 suites passed, original 100 lexical queries
86/86 correct record IDs, 20/20 empty unchanged. No frozen labels or
thresholds modified. The matrix is retained as a development diagnostic;
native verification and independent fresh human/evaluator corpus remain
necessary.

The old 9df270d native run's single failing assertion was the obsolete
expectation to clip 600-character records. Its contract is tested in the
portable adapter as well: four complete short records with exact JSON;
four local source cards and zero model payload for oversized rows.
The corrected packing test passed. Native signed bundle and restart
already succeeded; current combined source awaits native full run.

## Native confirmation

Native run 51770778522 (cbd7012, job 160056130185) reproduced the lexical 157/160 variation matrix with identical per-category counts, all 48 permission checks, native test/build/restart pass. This remains developer diagnostic, not independent acceptance.
