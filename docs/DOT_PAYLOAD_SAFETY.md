# Memory retrieval must not silently truncate evidence

## Reproduced defect

The previous implementation ranked and verified the entire saved record
(up to 1200 characters), then built the generator JSON with only
`String(d.text.prefix(360))`. It also clipped course calculation messages,
vacancy stacks and hypothesis verification conditions. This can remove the
answer, qualification, negation, or necessary linked fact after ranking.
An apparently correct retrieval ID is not a guarantee of an answer grounded
in the actual transmitted evidence.

A synthetic record contains more than 360 characters of unrelated notes
followed by a stated seminar time. The previous branch fails three new
assertions: local single question, compound question, and permitted cloud
question return a model payload instead of a safe local clarification.

## Bounded mitigation

Keep the existing per-field budgets (360 text, 180 calculation, 160 stack,
100 hypothesis verification). If **any** record in the selected evidence
bundle would be clipped, do not emit partial model payload, even for
multiple questions or a two-record alias proof. Display the already
authorized cards locally with an explicit explanation and source opening.
Short records still produce exactly the original complete JSON fields.
No new model, data access, permission, action, or larger context budget.
The original local source resolution checks owner, record version,
workspace generation, expiry, revocation and cloud session.

This is deliberately conservative, not a long-document answer extractor.
It favors showing the full original record on request over claiming an
answer from incomplete evidence. It does not assert that a character
budget is identical to a tokenizer budget. Exact support-span selection
with independently verified sentence/negation/multi-clause integrity
remains future work. A clarification is counted as a clarification,
not a correct empty answer or a complete factual answer.

## Verification

- Signed Swift 6.4.2 portable diagnostic: 45/45 tests across nine suites.
  The two 50-question lexical regression corpora remain unchanged,
  86/86 correct record IDs and 20/20 empty.
- Actual payload tests cover late facts, single and compound evidence,
  local/cloud selection, exact 360/361 boundary, alias proof, long
  hypothesis caveat, unchanged short JSON, full source opening and
  rejection after expiry or revocation. The adapter excludes
  platform-bound provider routing; no native security claim.
- Dialogue regression also checks no generator API call, no model
  payload, local operation, one displayed source card and no receipt.
  The subsequent test correction and 3/3 actual offline dialogue
  regression are documented in [search coverage](DOT_SEARCH_COVERAGE.md).
  Pending macOS CI.
- The previous real embedding recovery test is updated to require
  a locally resolvable card for the oversized record while valid
  embeddings for other records remain available. Native hybrid runner
  now exercises this test against the already isolated pinned runtime.
  It does not run in private reviewer-corpus mode.

No external account or personal record used. Frozen retrieval metrics
and thresholds are unchanged. This mitigation does not close M3.3.

## Native confirmation

Native run 51770778522 (cbd7012, job 160056130185) passed the corrected ContextTests packing contract and all 244 test declarations (one opt-in live skip), signed build/restart and the separate live embedding suite. No clipped record sent.
