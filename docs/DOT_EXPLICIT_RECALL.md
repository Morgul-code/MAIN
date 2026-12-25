# Explicit memory recall without corroborating context

## Reproduced defect

A question "Что ты помнишь о моей глиняной вазе?" was asked of a synthetic
profile containing only a seminar. The actual MemorySearch returned its
empty context. The former Dialogue sent the question to LocalProvider,
whose scripted response said that a red vase belonged to the user. The
unverified answer was then eligible for the saved conversation archive.
The new regression test fails seven assertions on b57aab4, including that
archive entry. A normal test model response is not evidence of a fact.

## Change

Only two narrow whole-question forms are recognized: "Что ты помнишь
о/об/обо ...?" and "Что записано в памяти о/об/обо ...?". The subject is
bounded to twelve letters/digits/hyphen words, no embedded commands,
punctuation, quotation, hypothetical lead-in or conjunction with further
advice. This deliberately does not classify general personal questions.

For these explicit requests, the client chooses read-only memory lookup
rather than proposal extraction; pending conversational edit state is
reset. If a valid selected evidence bundle exists, the normal provider
route is unchanged. Existing conflict/long-record local clarifications
also remain unchanged. When the evidence delivered is empty, the real
Dialogue gives a local statement that it cannot corroborate the answer
from accessible memory, not that the record does not exist. The response
does not claim a complete search. No generator request, action receipt,
source identity, archive entry or replay is created. The same generic
statement is used when the client cannot search because the workspace or
model is unavailable. Exact local card lookup remains available separately.

This is a narrow defense against unsupported claims, not a memory-ranking
improvement or a guarantee against hallucinations elsewhere. The prior
scope checks, cloud blocking, stale/revoked/cancel logic and source
navigation remain authoritative. The policy does not reveal whether a
blocked record exists.

## Verification

- Signed Swift 6.4.2 portable actual Dialogue/History/LocalProvider stream
  and MemorySearch, scripted transport: five tests passed, including
  baseline reproduction, positive actual evidence, revocation, unrecognized
  advice/quotation/hypothetical/compound forms and no archive contamination.
- Unchanged 45/45 lexical tests (86/86 relevant IDs, 20/20 empty across
  the 100-query fixture) and six scripted embedding/coverage tests passed;
  one opt-in real-model test skipped. Total 56 executed portable tests.
- Native synthetic restart smoke extended to exercise actual Client.submit
  with no provider running, checking no operation, no receipt, no source
  and no journal/cursor/queue change. Native signed restart actually passed in
  [run 51766055451](https://github.com/Morgul-code/MAIN/actions/runs/51766055451),
  as did all five native dialogue tests. The full suite still had one
  unrelated obsolete packing assertion; see release readiness.
- MainApp SwiftUI, PersonalClient and M1Smoke source syntax parsed on Linux;
  this is not a native typecheck or UI test.

The independent historical gate is not closed. No personal data, real
account, paid provider or external inference used.
