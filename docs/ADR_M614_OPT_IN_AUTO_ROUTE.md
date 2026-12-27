# ADR M6.14 — opt-in automatic route selection for a new personal draft

## Context

The M6.11 routing advisor uses explicit workload/complexity settings.
It does not classify natural-language requests and must never implicitly
switch a provider with unsaved conversations or transmit personal context.
Automatic inference for classification would itself consume a model call and
possibly disclose personal information before authorization.

## Decision

Introduce a separate **Новый чат · автоматический подбор** sheet with
session-only, default-off opt-in. The owner writes one new request there,
not into the current conversation. Optional cloud opt-in explicitly attests
that this exact request is nonpersonal and may be recommended a free route.
The sheet does not persist the text, settings or assessment, and cleans
its temporary values on dismissal.

A deterministic classifier detects workload (chat, memory, planning,
analysis, coding, testing), rough complexity and privacy indicators using
ordinary code only. Unknown requests stay local. Personal references,
credentials, identifiable-data markers, possible names, service requests,
local commands, explicit privacy instructions, pasted/multiline/large
data blocks, and memory requests never automatically qualify for cloud.
A short apparent general educational/technical question or arithmetic
expression may qualify only with the separate owner attestation. This
is a heuristic, not a PII guarantee; the application additionally invokes
existing credential, local-command, protected memory and status gates.
Those gates can ONLY strengthen the local-only decision.

User selects **Подобрать модель без отправки**, an advisory operation.
An actual current pinned Ollama and verified-free OpenRouter catalog
snapshot feeds existing ModelRoutingAdvisor, with the current **personal**
budget and estimated context/output. Simple work prefers local, while
complex explicitly eligible work may prefer available free cloud. If it
cannot be proposed before any selection, verified local can be suggested.
There is no cross-provider retry or automatic inference. An engineering-
sounding question in the ordinary chat does not silently consume the
engineering agent's budget; work-pair/engineering sessions remain separate.

The review only retains an in-process SHA256 digest, exact conversation and
provider/model/session identity (including the candidate OpenRouter credential session), profile scope, opt-in and route metadata, no raw request.
**Начать пустой чат с выбранной моделью и подготовить черновик** rechecks
that exact digest, consent, empty active chat, no parked temporary conversations,
same profile/provider/conversation scope, fresh catalog, free route and
current budget. If any change affects the recommendation, stop without
transferring text. The existing model-switch mechanism is used only after
the explicit button; the selected model must match before staging the exact
owner text, including whitespace, as a normal draft. No generation, memory
write, tool execution, key access or automatic Send is performed. Existing
provider checks still run when the user explicitly sends. A separate
explicitly edited manual draft after selection follows the ordinary
provider UI, not an unattended auto-route authorization.

The local planning estimate uses request bytes with a system-instruction
allowance and 512-token answer; cloud planning includes actual Persona byte
size and a framing allowance with a 2,048-token answer. These are estimates,
not exact tokenizer counts. OpenRouter still independently computes the
actual bounded final payload and encrypted budget reservation. No charge or
quota is inferred, and no paid route is available.

## UI integration

Embed `ModelAutoRouteDraftView(main: main, close: { autoRouteOpen = false })`
in a Settings or empty-chat modal. This isolated view/extension adds no
new persistent preferences or background model dispatch. The primary
composer's existing Send remains unchanged. A future longer-lived opt-in
would need explicit profile settings and exact request-level scope, not
implicit cloud consent.

## Verification

12/12 portable deterministic advisor/routing/budget/classifier tests passed
on Swift 6.4.2, plus 11/11 portable actual host/local/Dialogue tests including
the existing privacy-gate regression. Native Client tests check disabled
policy, stale/different text, occupied/new conversations, revocation,
and exact staged local/free-cloud draft without any generation request.
Native SwiftUI and Client tests require macOS runner. No real API key,
inference, personal data or paid operation used.
