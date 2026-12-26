# Gemini Developer API: isolated MAIN experiment

## Evidence and scope

26 December 2026: the owner verified an AI Studio project marked Free tier
without enabling billing, and ran a real test on his own Mac. System TLS
verified the endpoint. `gemini-3.5-flash-lite` returned HTTP 200 / OK;
`gemini-3.8-flash` returned HTTP 503; a later Flash-Lite synthetic pilot
(4 requests) returned 16/16 relevant memory IDs, 16/20 overall precision,
1/4 correct refusals, 13/16 exact memory tasks and 4/4 practical tasks.
The 3.8 comparison was cancelled before a response. These are owner-reported
synthetic results, not proof of unrestricted provider eligibility or
production accuracy. The key was never supplied to the developer.

Gemini is not a trusted fact verifier. Do not equate this provider experiment
with M3.3 acceptance. That gate remains failed; no personal data, real service
operations or M4 have been approved.

## Run the test in MAIN

Build the independent branch on compatible macOS/Xcode, then open Settings →
**Gemini · экспериментальные модели…**. This sheet is unavailable while in
the test-server lab or confidential mode. It is separate from the main
ChatGPT/local/demo provider selector, not a provider fallback.

1. Enter a key from the owner's eligible **Free tier** project in the hidden
   field. Never send it in chat, paste into source, share, or enable billing.
   Optionally save the key explicitly to the device-only Keychain. Loading and
   deleting are separate explicit actions; deletion is local, not remote
   revocation. No account token, secret or answer is stored in MAIN's profile.
2. Select Flash-Lite or Flash and one of five hardcoded synthetic scenarios.
   Verify the free project, acknowledge one request, and press **Отправить один тест**.
   The checkbox resets for each request. The app cannot verify billing tier
   or guarantee free limits; do not use a paid/billing-enabled project.
3. Expect the same model version, a complete answer and optionally token use.
   503 is reported as temporary unavailability, 429 as quota; no retry or
   model fallback. Cancellation clears the output and does not guarantee
   that already processed tokens are uncounted. Close clears transient state.

Only fixed imaginary prompts are accepted by the adapter. No arbitrary
prompt field, profile reads, memory, stored dialogue, action channel, Gemini
Search/tools, sync, network calls on startup, or reuse of ChatGPT consent.
The request uses a fixed HTTPS endpoint and the key only in the HTTP header.
The existing ephemeral HTTP transport disables redirects and uses TLS
verification. Error bodies and thought/signature fields are not displayed.
Model version must match exactly; incomplete/oversized responses or a key
echo are rejected. The separate Keychain entry uses device-only access and
is not in profile backups or synced preferences.

Free-tier Google data handling differs from paid tiers: review the official
[pricing](https://aistudio.google.com/docs/pricing) and
[regions](https://aistudio.google.com/docs/available-regions). An account's
ability to make one request does not override access/usage restrictions.

## Verification

- Exact Swift adapter compiled with signed Swift 6.4.2 on Linux; 5/5 isolated
  mock transport test groups passed (10 model/example request shapes,
  consent, credentials, fixed endpoint and payload, error mapping, no retries,
  invalid/mismatched responses and cancellation). Portable HTTP stub cannot
  perform external requests. No real API calls or credentials on the cloud.
- `GeminiKeychainTests` uses an isolated random test service name and fictitious
  keys on native macOS. SwiftUI sheet, real Keychain, real native transport and
  app restart require a native run. Linux only syntax-parses those files.
- Reproduce the portable adapter checks with `python3 -B scripts/dot_portable_gemini.py`
  on Linux Swift. Native `scripts/test.sh` includes the new test groups.

Next step is native compilation and the owner's explicit synthetic UI smoke,
then a design review of a provider-specific consent scope and freetier privacy
before any new route may use memory or arbitrary dialogue. No production
routing, personal-data use, automatic paid fallbacks, or silent relaxation of
M3.3's existing criteria.
