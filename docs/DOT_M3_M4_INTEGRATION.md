# M3 / M4 integration preview

This branch is separate from main, voice-m4, and dot/m33-independent.
Parents are d2983fc (named chats and automatic local memory) and b3b4b4c
(local Mac voice). The common base is 25e1049. The one textual conflict in
PersonalClient.sendQuestion was resolved by retaining the M3 conversation
and exchange ID guards, local automatic-memory capture and archive update;
the voice path independently observes the final Dialogue exchange.
The user can still explicitly send edited text, switch provider, cancel,
or use optional exact Gemini preview. No microphone is enabled in CI.

## Verification and release policy

- Original voice-m4 author reported 352 tests, synthetic Russian PCM
  recognition, local speech synthesis and signed release passing on their
  Mac; this is evidence for that branch, not yet integrated acceptance.
- Integrated CI validates full native unit tests, signed bundle, synthetic
  restart on xcode-27. The separate M3 branch retains the heavy held-out
  retrieval test; no repeated model download for this integration-only job.
- Need a real Mac owner check of microphone permission, activation/cancel,
  no background capture, changing devices, interruption, sound quality and
  persistent signing. Do not record the owner without explicit permission.
- Local preview only. M3.3 independent memory retrieval gate remains open;
  free-tier Gemini must not receive saved personal records. Voice transcribes
  only locally, then normal explicit text send follows the existing provider
  route. No automatic external actions, paid services or publishing main.
- Neither parent branch is changed. Do not deploy or merge into main until
  the owner reviews the acceptance results.

See [M4 implementation and limitations](M4_VOICE.md) and
[local daily-client roadmap](DOT_DAILY_MVP_PLAN.md).

## Daily-use corrections

The regular Send/Return path always approves its exact prepared Gemini
request internally, after the existing explicit free-tier session consent.
The legacy encrypted per-message-preview preference no longer changes this
path, including profiles that previously enabled it. The eye button still
opens an explicit local preview; cancel sends nothing. Key changes and
consent withdrawal still prevent transmission. No privacy scope was expanded.

A bounded local intent grammar also supports explicit conversational plan
requests, including a dictated first-person future task followed by "добавь
это в план на завтра", and "добавь в план на завтра ...". A task is proposed
through the existing approval/receipt flow; the named day becomes its
deadline (23:59 Moscow), and no appointment time or duration is inferred.
Ambiguous dates, missing titles and explicit clock times require clarification.
Quoted and hypothetical speech is not a new local operation. For these
supported commands there is no provider request, including in Gemini mode.
This is a deterministic first repair, not general tool calling.

The owner built and launched the preceding merged preview on macOS and
reported audible voice. The next acceptance must also exercise the ordinary
send route, old review preference, local task creation, and manual preview
cancellation. `DailyGeminiSendTests` uses an injected mock transport, and
`SpokenPlanTests` covers command and refusal cases without user data.
