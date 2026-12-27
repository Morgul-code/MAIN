# Public web search — provider-neutral, explicit no-payment modes

## What works

Open **Сервисы → Веб-поиск**. Choose a mode, enter a public-only question,
inspect the exact outbound query and chosen provider, and click «Искать · 1 запрос».
MAIN sends one search POST and shows up to three bounded evidence snippets and
source links with retrieval date (not publication date). Select sources to
copy, or insert them into the selected main chat's empty draft. Nothing is sent
to a model until separately sending that draft. Sources are untrusted; no link
is followed except an explicit owner click.

### Connections

- **Tavily · без ключа**: documented keyless header and no credentials. One
  neutral keyless cloud probe on 2026-12-27 returned HTTP 429; the free pool is
  not guaranteed. MAIN does not retry, switch plans, nor create an account.
- **Tavily · Researcher**: create your own account directly, check Researcher,
  no card, Pay As You Go off, set a per-key usage cap. Explicitly attest to those
  conditions and save the key in local non-synchronizing macOS Keychain.
  Published allowance is 1,000 credits per month and basic search one credit.
- **Exa · Starter Lite**: create your own account and key at
  [Exa dashboard](https://dashboard.exa.ai/), check free Starter plan, no card,
  auto recharge off, and set a per-key budget. Published allowance is $10
  monthly free usage credits, and Lite cost $0.004 per request for up to ten
  results. MAIN asks for three results and bounded highlights; this is cached
  content, not a live page fetch. It does not purchase credits, change billing,
  request synthesis, or call other endpoints. Exa's response includes an
  estimated dollar value, not evidence that a credit card was charged. The
  separate keychain item cannot read or delete the Tavily item.

The app never verifies that an arbitrary keyed account is free or that it has
remaining credits. Keyed requests may incur charges if a user later enables
billing; use a free account with no payment method, explicit provider-side
budget and no automatic recharge. No credential is sent to a different
provider by the host. A mode change clears prior attestation, preview and
results/key input. No live keyed request has been made to either service.

Official documentation checked 2026-12-27:
- [Tavily keyless](https://docs.tavily.com/documentation/keyless)
- [Tavily Search](https://docs.tavily.com/documentation/api-reference/endpoint/search)
- [Researcher pricing](https://www.tavily.com/pricing)
- [Tavily billing](https://help.tavily.com/articles/8298987937-billing-credits-usage-limits)
- [Tavily enterprise-only usage API](https://docs.tavily.com/documentation/enterprise/org-usage)
- [Exa Search](https://exa.ai/docs/reference/search)
- [Exa Lite](https://exa.ai/docs/search/quickstart)
- [Exa pricing](https://exa.ai/pricing/)
- [Exa billing and Starter credits](https://exa.ai/docs/admin/billing)

## ADR: typed M9 tool boundary

Keep this public-only connector independent of agent routing. A model may
propose only a string query through `PublicWebSearchQuery.toolName` (`web_search`)
and `toolParameters`. No provider/model selection, credentials, direct URL,
fetched content, user ID, memory, or free flags are model parameters.
Use `PublicWebSearchQuery.fromToolArguments(raw)` for strict one-property
JSON decoding (rejects unknown and duplicate keys, nonstrings, forbidden
query syntax). The trusted app/M9 host must validate the query, explicitly
show the exact text and authorize one public search for a concrete destination
UUID (chat or M9 request). Do not reconstruct queries from private records.
The syntax filter does not identify every private name; the user must verify.

Host calls:
1. `PublicWebSearchQuery(raw)` for a manual query, or
   `fromToolArguments(raw)` for a model's proposal. Choose the owner-selected
   `PublicWebSearchMode` (`.keyless` default, `.researcherKey` or
   `.exaStarterKey`). For a keyed mode, construct
   `PublicWebSearchCredential(key:..., mode:..., confirmedFreeNoPayment:true)`
   after profile-local provider-specific Keychain lookup and owner attestation.
   `PublicWebSearchCredential(key:..., confirmedFreeResearcherNoPayment:true)`
   still works for Tavily only. Credentials and modes belong to the host.
2. `Workspace.preparePublicWebSearch(query, mode:..., destination:..., credential:..., confidential:...)`
   creates a volatile, two-minute, exact preview and opaque mode+credential
   binding. It validates provider and credential compatibility.
3. Display that query, mode, destination and tariff; then call
   `executePublicWebSearch(preview, destination:...,
   ownerConfirmedExactQuery:true, credential:..., confidential:..., transport:PublicWebSearchHTTP(),
   isCurrent:{...})` only from actual scoped owner approval. The callback
   verifies this profile/chat/request/selected mode remains authorized before
   dispatch and on completion. M9 need not reapprove an already reviewed exact
   request; a changed query, destination, credential, mode or retry needs new
   review. A quota error never grants authority for a different provider.
4. Only use the typed result as untrusted evidence. `service` identifies where
   it came from. `evidenceText(selected:)` serializes selected snippets, titles
   and URLs with an untrusted-data label, including Exa cached-source caveat.
   If a remote model will receive these contents, follow existing approved
   context rules; do not send automatically or grant new tool authority.
   Failures are typed, not free-form provider error instructions.

This is not automatic M9 routing or a general browser. The existing
`OpenRouterProvider.proposeTool` API supports one forced named tool proposal,
not a model-selected list, feedback turn or full tool loop. A synthetic
regression exercises that exact existing transport contract with web_search,
strict arguments, real Workspace review/dispatch and typed evidence. There
is no second generation or automatic source transfer. M9 must register the
common tool in its actual dynamic tool catalogue, implement the evidence
feedback path and test whether a model chooses search vs other tools vs
ordinary response. Do not equate this forced-proposal test with autonomous
tool calling.

## Transport and provider registry

The private compiled `PublicWebSearchAdapter` protocol supplies endpoint,
bounded request and provider response parser; `PublicWebSearchProvider`
selects the adapter via the approved mode. Each provider has fixed official
HTTPS endpoint, no model-controlled URL, request flags, account or tariff.
A future adapter must define mode/credential/transport policy and typed
estimated usage, add keychain isolation and explicit review, preserve the
global attempt ledger, and pass synthetic contract/abuse tests before
enabling. An arbitrary URL input is not a trusted plugin mechanism.

Tavily: basic depth, no auto parameters, max three results, usage enabled,
answer/raw-content/images disabled. Exa: Lite, max three results, highlights
max 500 characters, no summary/livecrawl/objective/userIdentifier/metadata/
subpages or other extra endpoints. Shared transport has no redirects,
cookies, persistent credentials, automatic links, payment flows or
caller-supplied endpoint/proxy. 12s request/20s total resource timeout,
streamed body cap 256 KiB, bounded strict JSON/duplicate key checks, typed
safe errors. Sources are HTTPS hostnames (no direct IP/local/credentialed/
fragment URLs); titles/snippets are bounded and rendered as literal text.
Provider response request IDs accepted only as UUIDs, MAIN generates its own
exact ID. Source claims and date freshness remain unverified.

## Shared durable budget

Local encrypted replica counts attempts **before** dispatch, including failed,
interrupted, unknown-usage and crash-left reservations, across all modes.
Rolling 10/24h and 120/30d caps, five-second minimum interval, 429 cooldown
at least 60 seconds or reported Retry-After (capped to one day). No UI reset;
switching chat, key, mode or provider does not bypass guard. Backward clock
fails closed. Multiple instances serialize through authenticated replica lock;
stale instances cannot dispatch. Settlement merges only its reserved attempt.
No stored query, snippets, source URLs, provider request IDs or key in ledger.
Existing Tavily ledger remains decodable; separate Exa estimated cost in
integer millionths of USD prevents mixing credits, monetary estimates or
unknown usage. Unknown is never represented as a successful free request.
Unexpected >1 credit on Tavily basic or >$0.004 estimate on Exa Lite, including
otherwise invalid result payloads, and HTTP 402/433 put all search modes in a
durable stopped state pending manual investigation; no automatic reset.
A different/recreated profile is separate; same-UID filesystem/clock
tampering and current provider billing cannot be made cryptographically safe
by a local app. The provider account/key limit remains authoritative.

## Verification

Native unit and UI coordinator tests use synthetic responses and a disposable
local encrypted profile; isolated Keychain items are cleaned. Native signed
smoke `MAIN.app/Contents/MacOS/MAIN --ux-audit --public-web-search` and
`MAIN.app/Contents/MacOS/MAIN --ux-audit --public-web-search-exa` render service,
query, approval, results and draft. End-user Mac and real free-key
availability remain unverified. No paid operation or live personal data.
