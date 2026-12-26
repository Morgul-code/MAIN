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
