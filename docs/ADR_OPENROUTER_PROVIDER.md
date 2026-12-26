# ADR: Free-only OpenRouter provider (M6.9 core)

## Decision

Use the OpenAI-compatible HTTPS base `https://openrouter.ai/api/v1` and the existing ephemeral no-redirect Transport. GET /key probes credentials, GET /models supplies the current catalogue, POST /chat/completions is the only generation endpoint. The credential is a Bearer header only; key handling and protected storage are separate. No real API call or payment was made during development.

Free eligibility is fail-closed: select only openrouter/free or :free IDs that have unique catalogue records, explicit zero prompt and completion prices, and zero for every additional advertised pricing field. Missing required price, dynamic -1, structured/unknown pricing, paid request fee, or malformed record rejects the record. The local catalogue freshness interval is a safety design (15 minutes), not a provider rate limit. Requests have provider.max_price prompt/completion/request = 0, require_parameters, data_collection=deny, allow_fallbacks=false. No paid fallback array, plugins, web search, or images are requested; local fallback is the caller's choice. If provider-reported cost is nonzero, stop the route, retain the usage diagnostic, and never retry automatically. Strict privacy routing may make some free models unavailable. No claim is made that free routing or privacy is guaranteed by the application beyond these constraints and transport policy.

Streaming parses SSE, comments, stop, usage and [DONE]. Interrupted/invalid/cancelled responses do not complete; raw provider errors and key text are not returned. Usage counts represent dispatched inference requests, completed/failed and reported tokens; absent usage is explicitly unknown, reported cost is a known sum, not a billing statement. The core meter is session-local and resets on credential replacement; persistent per-module budgets belong above this interface. The API's current limits are not hardcoded. 429/offline/unavailable do not silently repeat. No external personal context or memory is acquired in the provider; the caller must authorize and minimize its supplied messages.

Tool calling is an isolated, explicit, single reviewed flat-string proposal. The caller must pass authorization and validity callbacks and canonicalize against local permissions. Only the exact named tool, required keys, enum and length bounds are accepted; duplicate keys rejected by AgentLoopContract. No execution, observation, tool result upload, agent loop or generic code execution occurs within the provider. Models not advertising both tools and tool_choice are not enabled for proposals.

## Official documentation consulted

- [Quickstart](https://openrouter.ai/docs/quickstart)
- [Provider selection](https://openrouter.ai/docs/guides/routing/provider-selection)
- [Model catalogue](https://openrouter.ai/docs/guides/overview/models)
- [Free-model router](https://openrouter.ai/docs/cookbook/get-started/free-models-router-playground)
- [Streaming](https://openrouter.ai/docs/api_reference/streaming)
- [Limits](https://openrouter.ai/docs/api_reference/limits)
- [Check key](https://openrouter.ai/docs/cookbook/get-started/migrate-to-openrouter)

Mock-only test suite covers key validation, exact free pricing, duplicate records, chosen model, request price guard, SSE/usage, wrong model, missing terminal sentinel, quota/network errors, split key echo, reported nonzero costs, explicit authority, strict named tool calls and argument validation. Native Swift execution is required on the integrated branch. A successful mock is not proof of real provider availability.
