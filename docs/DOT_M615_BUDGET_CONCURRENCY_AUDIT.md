# M6.15: independent budget concurrency audit

Baseline SHA: `a3750a39ebb6a484e5d648071fbfb01f64f2bfbb` (M6.14).
Synthetic data only; no key, API request, real account, or user profile was used.

## High: two stale profile writers bypass durable request cap and lose accounting

At baseline, `Workspace.reserveModelCall` obtains its ledger from the
in-memory replica (Workspace.swift:476–484), then `persist` atomically replaces
the encrypted file (454–462). Atomic replacement does not make the entire
read/check/write a transaction. The same risk affects `finishModelCall` (487–494)
and unrelated settings writes that copy the local model-budget field over a
newer disk state. A second Workspace for the same profile can spend a 1-request
cap again or overwrite an outstanding ticket. Separately launched copies of
MAIN are enough to create two independent in-memory replicas.

Minimal reproducer:
1. Set a synthetic personal budget of one request.
2. Open two Workspace instances for the same temporary profile.
3. Reserve in the first; attempt reserve in the second.
4. Save an unrelated setting from the stale copy; restart and inspect the ledger.
5. For late settlement, persist a newer setting from a freshly opened copy
   after the reservation, then settle the first copy's ticket with a synthetic
   nonzero reported cost. The settings change and billing-incident latch must
   both survive.

## ADR: cross-instance compare-and-swap

- Take a stable directory-inode flock around each encrypted replica write.
- Compare exact ciphertext read at load/last local commit with the current
  file. Unreadable/invalid file or lock failure refuses the write. A stale
  ordinary writer cannot overwrite a reservation, permission, or policy, and
  a stale reservation cannot reach the network. Close duplicate instances and
  reopen a stale profile before writing again.
- Settlement is different: its ticket was committed before network dispatch.
  It may update **only** that ticket in a freshly authenticated on-disk
  replica, preserving all newer unrelated fields and the unexpected-cost
  latch. A stale settling instance remains stale for subsequent writes.
- All existing zero-price, no-fallback-to-paid, budget and permission checks
  remain unchanged. No long-running file lock is held during an await/network
  call.
- Locks cooperate with the current application version; running an older
  unpatched writer simultaneously is unsupported. If the disk itself is
  inaccessible or lock unavailable after bounded wait, settlement can still
  fail: the reserved request remains charged/unknown, and the active provider
  blocks further calls. An unavailable disk cannot guarantee recording a
  subsequent provider cost; this is not a paid-route authorization.

## Evidence

`scripts/dot_portable_budget_replica.py --disable-sandbox` extracts exact
Workspace persistence/reservation/settlement methods, compiles the real gate,
budget models and tests under Swift 6.4.2, with a JSON-only synthetic codec and
minimal Workspace constructor. The original methods fail 7 assertions in
two race tests. Patched methods pass 4/4 tests, including the original
restart/accounting tests (without the encrypted-byte assertion on Linux),
exclusive lock release, stale initial creation, double-spend, and late
settlement. Native `ModelBudgetWorkspaceTests` retains real encrypted
storage checks and needs macOS acceptance.

## Remaining audit boundaries

- OpenRouter request body requires verified free catalog entries,
  `max_price` = zero, no paid fallback and no provider-data collection.
  Cloud tool calls return proposals; they do not execute actions.
- Plain OpenRouter history is bound to the exact key/session and explicit
  model label; local results, receipts and protected sources are excluded.
  Static code review is not independently verified native UI acceptance.
- A shared HTTP stream's generic status mapper treats HTTP 402 as provider
  failure rather than explicit billing/budget rejection, unlike the metadata
  and nonstreaming OpenRouter parser. This is diagnostic inconsistency, not
  successful paid dispatch. A distinct OpenRouter stream error can be added.
- Shared HTTP fetch reads the full response before imposing its size cap;
  shared SSE iteration checks line size after constructing a full line.
  A malicious/oversized upstream can temporarily allocate more memory than the
  declared bound. A byte-limited delegate/iterator is a separate transport
  hardening task.
