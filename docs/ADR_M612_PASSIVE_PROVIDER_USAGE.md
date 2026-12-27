# ADR M6.12 — passive usage telemetry for existing providers

The durable, enforcing OpenRouter budget remains separate and unchanged.
Other providers did not have sufficient safe price or entitlement metadata
to implement a monetary cap without misrepresenting costs or changing their
existing consent/dispatch contracts. This revision adds observation only,
with no additional requests, inference, provider retries, paid operations or
permission changes.

## Observation boundary

All counters are session-only, owned by a provider instance. They retain no
prompt, output, account or model identifier, API key, URL, service data or
timestamp. Fixed keys identify a contour and module; counters saturate
rather than overflow. In-flight tickets are transient, finish exactly once,
and are discarded on profile reset. Attempted means a generation request
was passed to the existing transport after its authority check, not that
the provider accepted it. Completed means generation returned successfully
at the transport boundary; it is not proof of a later application action.
Errors and cancellations retain known reported usage; missing values stay
explicitly unknown.

- Local Ollama: the final JSON response supplies prompt_eval_count and
  eval_count. If both are present the total is their exact sum; no text
  tokenizer guesses. Structured memory/mission/action proposals are counted
  in their known modules. Catalog and health checks are excluded.
- Gemini: the existing generation response supplies promptTokenCount,
  candidatesTokenCount, thoughtsTokenCount and totalTokenCount where
  present. Candidate and reasoning categories are displayed separately;
  we never fabricate a total from them. One request counted for every
  authorized generation, including HTTP failure/cancellation.
- ChatGPT Responses sharing: only explicit input_tokens, output_tokens,
  total_tokens, output_tokens_details.reasoning_tokens from the terminal
  SSE event. If the route reports only a total (or nothing), other fields
  remain unknown. Reasoning tokens form part of output; do not sum again.
- Malformed, negative, fractional, boolean, string, absurd or inconsistent
  totals are not treated as actual usage. Parsing is observational; it
  cannot change whether an otherwise valid provider reply succeeds.

No estimate of cloud cost is computed from token counts, a free-tier consent
or the subscription. Cost is unknown for every Gemini/ChatGPT request.
Local Ollama has no direct metered API charge; energy and time cost are not
measured. Module is assigned by the trusted dispatch call site rather than
the model. Generic chat remains chat; no inferred categorization of user
content. Work-pair scope is engineering only when explicitly bound by the
lane factory.

## UI integration

Embed `ProviderUsageTelemetryView(main: main)` under ModelBudgetSettingsView
or as a separate read-only diagnostic sheet. Its counters cover the main
provider instances only. An isolated lane can display
`ProviderUsageSummaryView(telemetry: local.telemetry)` or Gemini equivalent.
On root Client.workspace identity change call
`resetProviderUsageTelemetry()`; this invalidates outstanding tickets
before any new profile observations. The work-pair factory marks local and
Gemini instances with `telemetry.setContour(.engineering)`.
No Workspace field is added, no disk persistence, no cross-device sync.
A later encrypted per-profile telemetry store is a separate task, not
claimed by these session counters.

## Verification

Portable Gemini suite 21 tests passed (including exact parser, scope/reset
and real Gemini provider mock-transport telemetry). Portable actual LocalProvider suite 9 tests passed (including final chunk and structured-call counters). Native ChatGPT plan fixture inspects explicit and missing usage; native SwiftUI/PlanProvider need macOS CI. No real API key, model inference
or personal data used.
