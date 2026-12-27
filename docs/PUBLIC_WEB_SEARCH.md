# Public web search — Tavily, explicit no-charge modes

## What works

Open **Сервисы → Веб-поиск**. Enter a public-only question, inspect the exact
outbound query, and click «Искать · 1 запрос». MAIN sends one search POST and
shows up to three bounded evidence snippets and source links with retrieval
date (not publication date). Select sources to copy, or insert them into the
currently selected main chat's empty draft. Nothing is sent to a model until
you separately send that draft. Sources are untrusted; no link is followed
except an explicit owner click.

Default **Без ключа · бесплатно** uses Tavily's documented keyless header and
no credentials. One neutral keyless cloud probe on 2026-12-27 returned HTTP
429; the free pool is not guaranteed. MAIN does not retry, switch plans, or
create an account. Synthetic native tests do not establish live availability.

Optional **Мой бесплатный Researcher**: create your own account directly with
Tavily (no regional workarounds), check that the plan is Researcher, no card is
connected, Pay As You Go is off, and set a per-key usage cap in the dashboard.
Choose this mode explicitly, attest to those settings, save the key in local
non-synchronizing macOS Keychain. No key is required or loaded for keyless.
The key is never entered into the model, query, replica, logs or archive. Its
actual free plan cannot be independently verified by MAIN: Tavily's documented
organization usage API is enterprise-only. A keyed account can charge if
the owner enables billing; do not use paid keys. MAIN never enables billing,
retries, or automatically changes mode. No live keyed request has been made.

Current official references:
- [Keyless mode](https://docs.tavily.com/documentation/keyless)
- [Search endpoint](https://docs.tavily.com/documentation/api-reference/endpoint/search)
- [Researcher pricing](https://www.tavily.com/pricing)
- [Free researcher billing and hard-stop](https://help.tavily.com/articles/8298987937-billing-credits-usage-limits)
- [Organization usage API (enterprise-only)](https://docs.tavily.com/documentation/enterprise/org-usage)

## ADR: typed M9 tool boundary

Keep this public-only connector independent of agent routing. A model may
propose only a string query through `PublicWebSearchQuery.toolName` (`web_search`)
and `toolParameters`. No provider/model selection, credentials, direct URL,
fetched content, user ID, memory, or free flags are model parameters.
The trusted app/M9 host must validate the query, explicitly show the exact
text and authorize one public search for a concrete destination UUID (chat or
M9 request). Do not reconstruct queries from private records. The syntax
filter does not identify every private name; the user must verify.

Host calls:
1. `PublicWebSearchQuery(raw)`. Choose `.keyless` by default, or explicit
   `.researcherKey` with `PublicWebSearchCredential(key:..., confirmedFreeResearcherNoPayment:true)`
   from this user's checked free connection. Credentials belong to the host,
   not the model.
2. `Workspace.preparePublicWebSearch(query, mode:..., destination:..., credential:..., confidential:...)`
   creates a volatile, two-minute, exact preview and opaque credential binding.
3. Display that query/mode, then call `executePublicWebSearch(preview, destination:...,
   ownerConfirmedExactQuery:true, credential:..., confidential:..., transport:PublicWebSearchHTTP(),
   isCurrent:{...})` only from the actual scoped owner approval. The callback
   verifies this profile/chat/request is still authorized before dispatch and
   on completion. M9 need not reapprove an already reviewed exact request;
   a different query, destination, credential, or later retry needs new review.
4. Only use the typed result as untrusted evidence. `evidenceText(selected:)`
   serializes selected snippets, titles, URLs with an untrusted-data label.
   If a remote model will receive these contents, follow existing approved
   context rules; do not send automatically or grant new tool authority.
   Failures are typed, not free-form provider error instructions.

This is not automatic M9 routing or a general browser. It exposes a host API
and manual UI; the separate agent branch must register and exercise the tool.

## Transport and budget

Fixed HTTPS endpoint, basic depth, no auto parameters, max three results,
usage enabled, answer/raw-content/images disabled. No redirects, cookies,
persistent credentials, automatic links, payment flows or caller-supplied
endpoint/proxy. 12s request/20s total resource timeout, streamed body cap
256 KiB, bounded strict JSON/duplicate key checks, typed safe errors.
Sources are HTTPS hostnames (no direct IP/local/credentialed/fragment URLs);
titles/snippets are bounded and rendered as literal text. External page claims
remain unverified. Provider response request IDs are optional opaque UUIDs;
MAIN generates its own exact ID.

Local encrypted replica counts attempts **before** dispatch, including failed,
interrupted, unknown-usage and crash-left reservations, across both access
modes. Rolling 10/24h and 120/30d caps, five-second minimum interval, 429 cooldown
at least 60 seconds or reported Retry-After (capped to one day). No UI reset;
switching chat, key or mode does not reset. Backward clock fails closed.
Multiple instances serialize through existing authenticated replica lock; stale
instance cannot dispatch. Settlement merges only its reserved attempt.
No stored query, snippets, source URLs, provider request IDs or key in ledger.
Unknown credits are shown separately, credits are not money. Unexpected >1
credits on basic search (even malformed results), HTTP 402/433 put the search
in a durable stopped state pending manual investigation; no automatic reset.
A different/recreated profile is separate; same-UID filesystem/clock
tampering and current provider billing cannot be made cryptographically safe
by a local app. The provider account/key limit remains authoritative.

## Verification

Native unit and UI coordinator tests use synthetic responses and a disposable
local encrypted profile; isolated Keychain item is cleaned. Native signed
smoke `MAIN.app/Contents/MacOS/MAIN --ux-audit --public-web-search` renders
service, query, approval, results and draft. End-user Mac and real free-key
availability remain unverified. No paid operation or live personal data.
