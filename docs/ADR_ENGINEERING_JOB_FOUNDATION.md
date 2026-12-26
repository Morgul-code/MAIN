# ADR: Bounded engineering job foundation (M6.10 P2)

## Problem

The personal assistant and engineering agent must not share an unlimited model budget or action authority. Long engineering jobs require a resumable state machine before adding a host executor. Allowing a language model to invent terminal commands or arbitrary file access would violate the project's authority and privacy boundaries.

## Decision

Add an isolated typed engineering contour. `EngineeringPlan` contains an opaque selected project/workspace pair, an exact path/operation allowlist, objective, at most 16 steps, and per-step conservative token ceilings. Total planned tokens ≤ 40,960 and each step ≤ 8,192 are application safety envelopes, not provider rate limits. Only three operation kinds exist:

- read selected bounded relative source path (metadata receipt only);
- propose file edit (base/preview digests; no writes);
- propose test plan (typed unit/integration/regression/static-analysis category; no tests executed).

No shell command, network request, unrestricted file path, deletion, commit/push, executable code, provider invocation, or real source content handling exists in this module. Paths reject absolute/empty/dot/traversal segments, separators or encoded variants outside the ASCII allowlist, common hidden/credential/build names and key extensions. This is a conservative lexical check only. A future host must resolve the explicit workspace via trusted UI, validate actual root ancestry, no symlinks, case/canonical path handling, size limits, TOCTOU-safe opening, user-approved data scope and revocation immediately before each operation. Never use a persisted capability or model text as authority.

## Durable lifecycle

`EngineeringJobCoordinator` handles admission synchronously on MainActor through injected `EngineeringCheckpointStore` and `EngineeringBudgetHooks` interfaces:

1. Create a versioned paused plan and save revision 0 atomically.
2. Owner-approved trusted host provides an ephemeral matching `EngineeringWorkspaceGrant` of ≤24h. Grant does not encode or survive restart.
3. Reserve a separate engineering budget envelope. Save the active step as awaiting receipt with CAS before returning a one-shot in-process permit.
4. Host must claim permit immediately before access; claim checks the current durable revision, live grant, exact workspace and operation and consumes permit. This module never executes work.
5. Persist a strictly typed, bounded receipt before settling the reservation. Invalid/mismatched receipts do not permit another step.
6. Budget acknowledgement precedes next dispatch. Accounting errors leave pendingSettlement; only idempotent accounting can be replayed. Unknown reported usage conservatively consumes or retains the full reserved ceiling.
7. Restart converts ready→paused (fresh authority required) and awaitingReceipt→needsReconciliation (never redispatch). Owner may reconcile the actual trusted receipt or record unknown, which is terminal. Receipt already checkpointed before settlement survives restart and can be re-settled idempotently without redoing work.
8. Cancel clears one-shot authority and prevents new permits. An active possibly dispatched operation remains needsReconciliation. Claimed work is not represented as cancelled without resolving its outcome.

Persistent state includes revision, plan (bounded objectives/path metadata), reservations and receipts (digests, byte/case counts, safe status, token count). It excludes source/diff bytes, command output, secrets, grant, dispatch permit and host file paths. The codec validates versions, bounds, step correspondence, unique reservations, state/receipt invariants. It is not encryption or evidence authenticity. Production store must provide transactional CAS with durable acknowledgement and private authenticated encrypted storage. The existing MAIN secure store and authority system are the intended host; they have **not** been wired yet.

Budget adapter must implement a separately enforced engineering pool, reserve the exact envelope or deny, idempotent *open* reservation keyed by job+step, never return already settled reservation as open, and idempotent durable settlement by reservation ID. An interrupted reserve before job checkpoint can leave a hold without a permit; adapter must recover such holds conservatively and only reclaim when known not dispatched. If a failed checkpoint can be verified unchanged, coordinator tries known-not-dispatched settlement; otherwise leaves hold for reconciliation. No paid operation is authorized.

## Verification

Run `PATH=<Swift toolchain>:$PATH python scripts/dot_portable_engineering.py --disable-sandbox`. Exact Swift source compiled using Swift 6.4.2 Linux; 10/10 tests passed on synthetic metadata. Test fixtures cover allowed paths, exact scope and grant expiry, bounded plan, dependency-free happy path, durable revision CAS, actual synthetic temporary-file atomic checkpoint reopen, restart reconciliation, cancellation, stale claim, forged/mismatched receipt, unreadable/unsupported checkpoint version, known/unknown usage, settlement failure and idempotent accounting replay. No user project files, credentials, LLM, account, network or real executor used.

Native macOS integration, production encrypted persistence, real scoped executor, user selection UI, durable engineering budget implementation and permission/receipt provenance tests remain separate future work. Do not market the foundation as autonomous coding or execution.
