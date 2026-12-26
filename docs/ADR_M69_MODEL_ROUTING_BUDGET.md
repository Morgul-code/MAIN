# ADR M6.9 — provider-independent routing and usage accounting foundation

**Status:** implemented as a standalone MainCore policy and Codable journal;
native caller wiring/persistence is a separate integration task.

## Decision

Use an explicit pure model catalogue rather than choosing a provider from a
prompt or embedding a list of mutable model offerings. `ModelRouteCandidate`
describes provider/model identity, local vs cloud, availability, known price,
context capacity and supported capabilities; the caller builds it from verified
provider capabilities and a freshly checked catalogue. `ModelRouteRequest`
describes workload, complexity, contour and privacy, token bounds, capabilities
and an optional explicitly selected model. The output is a single route, an
explicit local fallback, or unavailable. Routing is a proposal, not consent or
dispatch. The actual provider adapter must still verify the selected model,
approved destination and exact outbound context just before each request.

The router defaults to on-device for simple/memory work and known-free cloud
for difficult work with reviewed outbound context. Local-only cannot select
cloud. Coding/testing requires a code-capable candidate; tools/streaming/etc.
are explicitly requested capabilities. Unknown price/context capacity,
duplicate identities, and unavailable models fail closed. Paid models are never
automatically selected: an exact selected identifier AND matching approved
metered rate is required, with an independent budget check. An unavailable
explicitly selected model can only fall back to local if enabled. No implicit
cross-provider cloud transfer, retry, or model substitution.

`ModelBudgetLedger` is a Codable journal of reservations and measured usage,
without message text, account details, credentials or provider response text.
Each reservation belongs to the **personal** or **engineering** contour and a
functional module. Counters are independent by contour and UTC day/month;
module-filtered totals support dashboards. Before dispatch, reserve a trusted
input/output upper bound and the conservative estimated cost, checking both
daily and monthly request/token/cost caps. Paid routes require finite monetary
caps for both periods. Integer micro-USD rounding is upward; overflow and
unknown rates are failures, not zero. On finish, settle exactly once using
measured usage and the greater of reported or catalogue-derived cost. Unknown
tokens retain their reserved bound and unknown indicators; a failed/uncertain
request counts, and a pending reservation survives restart. Request attempts
are charged to the reservation period, even when streaming crosses midnight.
A reported overrun is visible and blocks subsequent requests against exceeded
caps; it cannot retroactively prevent provider-side billing.

## Integration contract

1. Build verified catalogue and explicit privacy/capability route request.
2. On `.selected(candidate)` or `.localFallback(candidate)`, independently
   confirm transport eligibility and user consent; prepare bounded prompt
   and provider max-output parameter. Never treat routing as authorization.
3. On a single serial executor/profile transaction, reserve using the matching
   contour's owner settings and save the ledger **before** dispatch. Suggested
   initial free-only paid-cost caps: `costMicros: 0` daily and monthly. Failed
   persistence means do not dispatch. Example:

   ```swift
   let ticket = try ledger.reserve(
       estimate: .init(inputBound: promptBound, outputBound: maxOutput,
                       price: candidate.price),
       module: .chat, contour: .personal,
       limits: personalLimits)
   // Persist sealed journal atomically, then dispatch exact candidate.
   try ledger.finish(ticket: ticket, usage: .init(
       inputTokens: providerInputTokens,
       outputTokens: providerOutputTokens,
       costMicros: providerCostMicros))
   // Persist again; a nil measurement is unknown, never inferred zero.
   ```

4. If the provider fails, record unknown usage, do not auto-retry. If local
   fallback is explicitly enabled, make a **new** route/reservation with
   on-device price and same contour; never reroute private context to another
   cloud service.
5. The same ledger can report personal vs engineering by day/month and
   separately for individual modules. Do not shift requests between contours
   to avoid caps. Cache and context reduction are caller functions; no
   content is stored by this ledger.

## Limits

This is accounting/authorization foundation, not a real provider call,
tokenizer, context compressor, full orchestration engine, or persistence
migration. Caps bound trusted estimates, not provider implementation; the
caller must enforce actual request bounds, detect unexpected billing and
disable the route. Unknown usage is conservatively counted against the bound;
never delete pending entries to reclaim quota. Journal hard limit 100k entries
fails closed; archive/retention with durable aggregate checkpoints is future
work. UTC time prevents locale ambiguity; clock rollback rejects reservation
until time is trustworthy. Existing encrypted Workspace will own the durable
profile journal; this module never writes plaintext user data.
