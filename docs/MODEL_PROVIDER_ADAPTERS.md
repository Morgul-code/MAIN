# MAIN model adapter contract and supported reasoning control

## Owner controls

The actual ordinary-chat provider is still selected with the existing picker.
For an account-visible, explicitly supported ChatGPT model, the compact
brain-menu beside the picker and its matching Settings control expose Auto,
Low, Medium, High, XHigh and Max. Auto omits the parameter, preserving the
provider default. Explicit levels send the documented Responses API
`reasoning.effort` field only on ordinary chat requests. They include a finite
16,384 output-token ceiling (reasoning and text included); a response can be
incomplete at that ceiling. Higher effort consumes more included plan usage.
MAIN does not enable credits or paid fallback. Provider rejection is shown
as a failed turn, never silently resent or routed elsewhere.

The setting is intentionally volatile: model/catalog/account/permission change
resets Auto, and it is not saved across app restart. An effort change cannot
reuse an old exact reviewed-context preview. Changes to ordinary-chat effort
do not modify the existing strictly bounded structured action/agent requests.
The selector doesn't appear for unsupported or unconfirmed model capabilities.
Any other model slug is conservative Auto only. No guess from a display name.

Official references checked on 2026-12-27:

- [Sign in with ChatGPT: Models and inference](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference)
- [Reasoning controls](https://developers.openai.com/api/docs/guides/reasoning)
- [Deployment checklist: exact model families and supported Responses efforts](https://developers.openai.com/api/docs/guides/deployment-checklist)
- [GPT-6.3 Astra](https://developers.openai.com/api/docs/models/gpt-6.3-astra)

The SIWC documentation specifies the public Responses endpoint; support of an
individual account's additional request fields has not been live-tested. Exact
documented model IDs must also be present in that account's visible model list.
No hidden endpoints, token credentials, regional workarounds, real account or
paid request were used. A real user account may still reject an option.

## Provider architecture / ADR

Extend the existing `AIProvider` rather than create a separate chat pipeline.
Every registered adapter can adopt DescribedModelProvider to expose `ModelProviderDescriptor`:
stable provider/model identity, selected model text, readiness, actual MAIN
capabilities, proposal boundary, and supported reasoning choices. An adapter
with no descriptor or unconfirmed choice provides no inferred capability.
`ModelProviderRegistry` resolves a unique exact identity against configured
live adapter objects, without network discovery or inference; duplicate
identities fail closed. The native picker checks the same current object,
descriptor and readiness when changing settings. The existing `Dialogue`
performs actual generation and observes a descriptor change before dispatch.
Provider-specific endpoints, validation and account credentials remain inside
their existing adapters. A new compile-time adapter may implement AIProvider plus DescribedModelProvider
and register itself; arbitrary URLs, remote keys or unknown paid catalogues
are deliberately not accepted as plug-and-play model routes.

Current descriptors cover pinned Ollama, signed-in ChatGPT, Gemini Developer
and verified free OpenRouter catalogue. Gemini's MAIN transport emits one
completed result rather than a stream; tool-only OpenRouter models do not
advertise ordinary chat or code generation. Its single tool proposal is not
a tool execution or general tool loop. No assumption of external tool
availability grants access to local records or public web search.

For M9, consume selected adapter capability metadata and resolve the exact
configured adapter; bind the reviewed operation to the current account,
session, model, privacy and allowed context. Keep execution and consent
in the trusted host. Register `web_search` as a separate provider-neutral
tool (see PUBLIC_WEB_SEARCH.md), never as a provider's paid built-in tool.
Existing local controlled proposals and reviewed remote proposals remain
distinct from a dynamic, multi-tool loop. This change does not implement M9,
automatic tool selection, model switching, arbitrary cloud endpoints,
new provider authentication or a universal paid route.

## Verification

Synthetic tests cover exact identity and duplicate registration, replacement
of one adapter with another through Dialogue, selected effort carried into
the ordinary-chat request, default omission, supported slug gating, stale
review/scheduled-send denial, no automatic retry after capability rejection
and the native Client.compose entry point. No external API tests are performed.
