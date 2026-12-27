# ADR M6.22 — unexpected paid usage in rejected replies

Status: candidate; promote only after exact native CI. No live key or API call.

## Problem

All generation requests already require a fresh explicitly selected free catalog entry,
zero prompt/completion/request price caps and a durable profile budget reservation.
Actual nonzero provider cost triggers a profile-wide incident latch. A malformed
usage envelope or provider error response could previously be rejected before the
validated usage decoder captured its explicit numeric nonzero cost.

## Decision

For independently rejected bounded JSON envelopes (stream frames or tool HTTP
errors), inspect only the structured top-level numeric `usage.cost`. A nonzero
number latches an unexpected billing incident and closes the catalog route;
settlement still records malformed metering as unknown. Do not interpret strings,
Booleans, null or missing values as known money, fabricate token totals, expose
provider response data, or retry. The ordinary complete usage path is unchanged.
The profile budget authority persists the incident and denies future generation,
including after an explicit catalog refresh. Metadata refresh itself does not
perform inference. Existing explicit local fallback stays available.

This mechanism detects evidence reported by the provider; it cannot guarantee
that a third party will honor the submitted zero-price constraints or report
billing accurately. No paid call is authorized by the client. A provider with
unexpected billing evidence is stopped rather than silently retried.

## Verification

Synthetic mock regression tests cover malformed/error SSE frames with explicit
cost, zero/null/string/Boolean controls, and a non-200 tool reply. The rejected
second reservation does not mutate the frozen profile budget or dispatch HTTP.
No real provider, key, account or personal data used.
