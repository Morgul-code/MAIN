# ADR M6.15 — additional module-level OpenRouter budgets

## Decision

The existing durable personal/engineering contour budget remains the
mandatory outer limit. Owners may additionally specify independent daily
and monthly **request and token** ceilings for a typed module. An empty
field means no additional module ceiling (it does not disable the parent
ceiling); zero explicitly blocks that resource. No default module limits
are imposed. There is no module monetary authorization, and the enforcing
profile continues to admit only verified-free estimates with an effective
zero USD contour ceiling.

The authority derives the module from the trusted application route, not
model output or arbitrary prompt classification. Currently ordinary
OpenRouter chat is .chat, reviewed cloud action proposals are .planning,
and isolated work-pair calls are .engineering in the engineering contour.
The module picker also prepares limits for the other existing typed modules,
which need not have their own remote calls today. The advisor's predictive
reservation uses the same ordinary vs tool distinction.

## Atomicity and accounting

One existing ledger reservation checks all four ceilings (contour day/month
and module day/month) at the same UTC reservation time. The module check
reads the very same ledger entries filtered by contour and module, then one
ticket is appended. It is not a second reservation or a parallel ledger.
Rejected attempts mutate nothing and dispatch no generation request.
Settlement still records exactly one actual/unknown usage report against
that ticket. Pending/unknown consumption retains existing reserves, actual
overruns consume the real values, and previous usage cannot be deleted by
editing settings. Separate contours are never substituted. The existing
global clock rollback, ledger exhaustion, and unexpected billing block
remain enforceable. A read-only effective module remainder uses the
minimum of the owner contour and module remaining ceilings (and is zero
for disabled, billing-blocked, capacity/clock-invalid state). It is not
a forecast of provider account quota.

## Persistence, migration and stale edits

Module policy records live inside the already authenticated-encrypted
Workspace replica, updated synchronously through the same atomic
budget-field persistence path that protects against stale sync copies.
The old profile shape had no modulePolicies field; actual absence
migrates to no additional caps while preserving contour configuration and
all historical pending/settled entries. A present null, invalid negative
or null cap, duplicate module/contour key, empty persisted policy,
wrong contour/module mapping, or inconsistent free-only ledger is
rejected rather than silently made unlimited. The encrypted profile
must authenticate and decode successfully before Workspace can be
bound to a provider.

The editor loads a module policy and passes its expected value when saving.
If another owner edit changed it in the meantime, the save fails and the
user can reload and make an explicit new choice. The parent contour
configuration and prior consumption are never overwritten by a module edit.
Existing single-Workspace MainActor serial mutation is preserved; independent
processes writing the same profile concurrently remain a separate unresolved
storage-locking issue. There is no change to provider network transport,
credential consent, retries, or spending.

## UI

Budget Settings includes a module selector for the selected contour and
four optional fields with clear inherited/zero semantics. Daily/monthly
usage, reserves, known input/output, requests lacking actual token/cost
reports, and effective remaining local caps are shown. Removing additional
limits never relaxes the parent cap or unlocks a billing incident.

## Verification

Portable Swift 6.4.2:
- 13/13 advisor/budget/module tests, including dispatch-module distinction.
- 26/26 actual OpenRouter transport and budget tests against mock-only
  transport; module-denied chat never reaches network while a separately
  permitted planning proposal succeeds.
- Codec migration, negative/null/duplicate/wrong-scope corruption,
  optimistic edit conflict, pending reservations, UTC monthly reset,
  actual/unknown token accounting and clock rollback tested.
- Native Workspace test builds an old authenticated-encrypted replica,
  migrates without losing historical reserve, saves module caps, verifies
  restart/conflict/exhaustion, and rejects tampered ciphertext. This and
  SwiftUI require native macOS runner. No real API key, personal data or
  paid operations used.
