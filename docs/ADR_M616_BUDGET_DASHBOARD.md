# ADR M6.16 — a usable daily budget dashboard

## Context

The budget editor exposed all six contour fields, module fields, and
diagnostic counters at once. This is correct for administration but noisy
for daily use. The owner primarily needs to know whether the app can afford
another request and distinguish personal from engineering spending.

## Decision

Show the saved policy, not unsaved editor values, as a simple dashboard:
personal/engineering selector, Free-only price rule, owner budget state,
today and month cards with remaining request/token counts, progress,
and the lower remaining amount across both periods. Progress uses actual
charged/reserved token counts and never exceeds 100%. The Free · $0 badge
states the permitted route price, **not** an asserted account balance or
actual invoice. Disabled contours, unexpected billing, exhausted ceilings,
clock rollback, and saturated/invalid ledgers have separate non-ready
states. The dashboard does not claim that OpenRouter has external quota
or a reachable model.

Three preset drafts — economical, ordinary, intensive — populate only
request/token ceiling fields. They are suggested **local application limits**,
not provider quotas. The currently entered cloud toggle and money fields,
existing module limits and accrued usage are preserved. No preset saves
unless the owner presses Save; Restore returns the saved values. A stale
editor checks current policy and profile before committing. Zero/cost
fields and custom caps remain accessible. Monetary controls are advanced
because paid routes are still prohibited.

Collapse settings, module details, and diagnostic values behind clear
disclosure sections. Within module details, show effective remaining
capacity after both contour and module ceilings first, followed by optional
module editing and accounting details. Pending and missing usage are
explicitly distinct from known tokens and cost. A missing provider report
or retained reserve must not be presented as a zero-cost measured
completion. The durable ledger does not encode a distinct failure-status
count; users can see current-session failure counts in the OpenRouter
provider diagnostics, while budget totals still charge reservations
after an error.

ModelBudgetPresentation is read-only pure code for number grouping, exact
micro-USD formatting, bounded meter arithmetic and preset draft creation.
The dashboard, Workspace, and all provider dispatch/authorization behavior
remain separate; no schema, network, policy enforcement or permission
change is introduced.

## Verification

17/17 portable Swift 6.4.2 tests passed, including:
- exact formatting of zero, unknown, large integers, and micro-USD;
- bounded progress for zero and exceeded ceilings;
- pending/actual usage and daily/monthly minimum, disabled/clock/billing
  state, inherited module ceiling, and no fabricated provider quota;
- preservation of enablement, cost fields, module caps and ledger while
  creating a reversible preset draft.
Native SwiftUI syntax parsed, native compile and visual sizing still require
macOS integration runner. No real API request, payment or data used.
