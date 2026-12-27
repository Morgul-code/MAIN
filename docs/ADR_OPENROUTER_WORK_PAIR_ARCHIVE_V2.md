# ADR — OpenRouter work-pair encrypted archive v2

The existing opt-in, local, encrypted Workspace replica now supports eligible ordinary OpenRouter exchanges/drafts in each panel. The key stays in Keychain/RAM. A domain-separated HMAC proof includes the provider, lane label and exact API key, under the profile's stable private scoped key. The current Workspace navigation identity validates the ephemeral authorization only; it is deliberately not included in the persistent proof, because that identity changes after restart.

Each OpenRouter session contains a verified-free-shaped model ID and its own 32-byte lane proof. The previous Gemini proof remains separate and unchanged. V1 archives decode and migrate to V2 without fabricating router metadata. Unknown formats, malformed proofs, paid-shaped router IDs and cross-provider metadata are rejected. The current free catalog is still authoritative for actual inference: shape alone is not enough.

Restoration requires the same credential, matching lane proof and current local Workspace identity. The saved history remains deferred until the user explicitly connects the matching saved key; no network activity is triggered. Once locally restored, the old model is shown even if no longer offered. An explicit catalog refresh is required before dispatch; only the same, freshly verified free model is permitted. If unavailable, the user may copy the old dialogue and explicitly clear it to select another model. The engineering budget and existing input/consent guards remain mandatory.

Users can delete a single saved router dialogue without touching the other panel, another provider or Keychain. Turning off archive opt-in deletes stored snapshots. Deferred OR entries survive unrelated Gemini resets and periodic local saves. Sensitive input, local/tool results, attachments, partial outputs, credentials and cross-lane history never enter the OR archive. Existing local and Gemini archive policies are unchanged.

Tests use synthetic keys and mock providers; actual authentication and network inference are not tested.
