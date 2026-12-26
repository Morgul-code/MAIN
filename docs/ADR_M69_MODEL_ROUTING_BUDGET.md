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

## M6.10: OpenRouter integration

The OpenRouter transport now requires a bound `ModelBudgetAuthority` before any
text generation or tool proposal dispatch. A configured key and successful
catalog check are insufficient. Workspace implements the authority using the
same authenticated encrypted replica as the rest of the profile. A missing
budget field in existing replicas defaults to personal cloud enabled and
engineering cloud disabled. The limits are finite owner application policies
(50 requests/day and 1,000/month personal; 10/day and 100/month engineering,
plus token ceilings), **not advertised OpenRouter free-plan limits**. Both
default to $0. Even a positive configured monetary budget cannot admit a paid
model through this transport: the effective cap stays $0 until a future
explicitly reviewed paid-route implementation exists.

The app binds the primary provider to its current Workspace and the work-pair
or future coding provider must explicitly bind `.engineering` and
`.engineering` module, never fall back to personal quota. Both lanes share
the same serialized authority, not independent ledgers. Current cloud tool
proposals belong to the personal planning module; ordinary chat to personal
chat. The app quota is per profile and all configured keys; changing a key,
model, or provider session does not reset usage. OpenRouter still imposes its
own shared account quotas, so a separate software budget does not guarantee
remaining personal capacity if its account quota has already been consumed.

Dispatch estimate uses actual serialized payload bytes plus 256 as an explicit
conservative approximation of input including framing, and dynamically caps
max output to 2,048 or smaller to fit the fresh catalog context. This is not
a tokenizer guarantee. Reservation is persisted before network access and
consumes the UTC day/month in which attempted. Every completion or failure
settles once; missing usage retains the reserve, and missing cost is labeled
unknown even when free pricing is expected. Settlement captures provider
reported cost as micro-USD rounded upwards; nonzero or nonsensical negative
billing trips a durable profile block even when the owner configured positive
cost ceilings. A failure to save accounting disables subsequent dispatch in
the current provider process; the prior reserve survives on disk. A failure
before reservation sends no generation request. Catalog and key-validation
requests are metadata operations, not metered LLM generation.

Budget persistence cannot be overwritten by a stale Workspace sync copy.
Existing policy and accounting are owner device-local and not synchronized
to the server or transmitted to the model. The settings view edits the six
finite ceilings per contour, shows actual and reserved/estimated data,
pending calls and unreported usage. It does not expose a paid toggle or reset
a billing incident. Local model consumption, Gemini/ChatGPT provider accounting,
cross-process profile-level concurrent locking, long-term ledger compaction,
provider-specific tokenizer guarantees and full provider-neutral runtime
routing remain follow-up work. App limits cannot prevent the remote provider
from overreporting billing or exceeding its requested max output, but known
overruns are charged and future metered dispatch is denied.

Verification: Swift 6.4.2 portable package ran the actual routing, ledger,
budget authority and OpenRouter transport against mock transport and extracted
platform-neutral dialogue/schema types; 14 tests passed. Native SwiftUI and
Workspace encrypted-restart test still require the macOS integration runner.
No real API requests, credentials, or personal data were used.
