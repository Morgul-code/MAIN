# P0: read-only operation status after restart

The local reducer now looks up a journal operation by a unique eight-character
prefix or full UUID. A query without a number, a missing/ambiguous number,
conflicting terminal outcomes, or a queued write never asserts success. If the
queue remains present it takes precedence over a historical commit marker.
When a persisted commit/cancellation exists, the output explicitly describes a
historical **local** journal record rather than a new receipt or an external
service check.

The app routes this request before proposal extraction, memory retrieval or
provider use, including when a model is unavailable. It does not refresh the
server, retry a pending write, read stored record content, or mint an
ActionReceipt. The demo mode does not expose a workspace journal. The ID in
the journal can be selected and copied. Error paths clear any transient badge.

Verification:
- Swift 6.4.2 isolated Foundation/MainDomain adapter: 22/22 tests, including
  four operation-status groups. Checks cover recognized status questions,
  persisted event encode/decode, pending, denied, discarded, missing,
  contradictory outcomes, multiple IDs and prefix collisions. Lexical
  retrieval regression remains 86/86 records and 20/20 empty.
- App source syntax parsed. Added native provider-routing test and real
  signed-app two-process restart smoke: after persistence, offline status of
  a committed and cancelled operation via Client.submit; no model, new receipt,
  queue change or new journal entry. Native build/run remains to be verified.

This is not a solution to all possible false claims in arbitrary model text.
The existing provider disclaimer and receipt separation remain essential.
No private data, external account, network write or permission change tested.
