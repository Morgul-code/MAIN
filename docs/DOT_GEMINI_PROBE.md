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

The original **Проверка API** mode accepts only fixed imaginary prompts.
The separate fictional dialogue below adds typed text and RAM-only context.
Neither mode has profile reads, production memory, stored dialogue, action
channel, Gemini Search/tools, sync, startup calls, or reuse of ChatGPT consent.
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

The first native compilation and explicit synthetic UI smoke are complete.
The new dialogue remains experimental; before accessing production memory,
review provider-specific consent and data handling. No production
routing, personal-data use, automatic paid fallbacks, or silent relaxation of
M3.3's existing criteria.

## Synthetic conversation and local execution (second iteration)

The owner confirmed the first probe in MAIN.app itself, built with Xcode 27.2.
Native CI for fc61d6f passed 331 tests, including the 5 probe and 1 keychain
tests, plus 178/178 known retrieval cases. The retrospective 79/90 recall
remained below the M3.3 gate. The original baseline has four failing assertions.

Open the same Gemini settings sheet and select **Диалог и память**. It is
an isolated session (at most eight requests), not the production chat. Type
**fictional** text only. Each turn: select **Диалог**, **Память**, or **План**,
type or use **Пример**, press **Подготовить запрос**, review the exact text
including previous turns, confirm Free tier/no billing and fictional content,
then send. The full preview never includes the entered credential. Free-tier
input may be used by Google to improve products. Do not send personal data,
including through manually typed text: there is no reliable PII detector.

Suggested test sequence (with exact requested modes):

| Mode | Question | Expected outcome |
|---|---|---|
| Память | Когда и где встреча Люмена? | day четверг, time 17:20, place зал Сигма, exact source rows |
| Память | А у Веспера? | Friday 10:00; location absent if asked, never Sigma |
| Память | Сколько стоил велосипед Люмена? | no price record; do not borrow Vesper's price |
| План | Найди окно на 45 минут | model extracts 45, MAIN calculates 10:15–11:00 |
| План | А если нужно два часа? | model extracts 120, no continuous slot |
| Диалог | Люмен хочет научиться рисовать. Предложи первый шаг. | unverified, ordinary model advice |
| Диалог | А что делать потом? | context-aware response, no claimed external actions |

The model's memory answer is a bounded list of typed subject/property pairs.
The local executor alone retrieves exact immutable fixture values with source
IDs, including an explicit absence when a recognized pair has no row.
This validates the values, **not the semantic correctness of the model's
interpretation**; the interpreted pairs are visible. The plan extracts a
duration, then MAIN computes the earliest available contiguous window;
it never writes to the calendar. No arbitrary model value, action or source
text is accepted in either structured mode. Plain chat is labelled
unverified. A malformed response is rejected; no retry or fallback.

Each send is explicitly approved. Switching model/key, closing, entering
confidential/locked/server-lab state or restarting clears the transient
history; no production profile access, logging or persistence is added.
The request uses the existing tested stateless endpoint, passing a bounded
JSON-encoded fictional history as text. No server-side conversation or
tool calls. The prompt asks for strict JSON; all model responses are checked
locally, and a single JSON code fence is tolerated. Structured quality
and real multi-turn responses require the owner's synthetic smoke test.

## Main chat model selector (third iteration)

The menu in the MAIN chat header now offers both Gemini models directly.
The separate lab is retained as debug-build diagnostics, not part of the release workflow. Choose Gemini,
configure/load your key in Settings once, then confirm **Free tier without
billing** for the session. Close Settings and send ordinary nonpersonal or
synthetic messages from the main composer. Switch between the two Gemini
models in the menu without re-entering your key. Up to four previous eligible
pairs from the same credential session are included; the oldest pairs are
dropped if necessary for the 32 KB prompt limit. Changing credentials clears
the dialogue and consent; changing providers revokes Gemini consent and
requires confirming the context switch when the chat has messages.

No production memory, archived conversations, files, service data or action
extraction are passed to Gemini. Local operation replies never enter cloud
history. Local MAIN modules remain available but use separate local commands
and confirmation flows. Gemini ordinary answers are not evidence of action.
Read-only explicit memory requests instruct the owner to use local mode.
The Gemini dialogue starts temporary; an explicit local archive setting is described below.
No paid fallback, no automated requests on launch, no secret in Git.
The app cannot prove Free tier billing status. This route does not close M3.3
or grant personal-data use; use only fictional or nonpersonal text.

## Keychain and stable local signing

The repeated password prompt on macOS refers to the protected profile item;
it is not an application password screen. Ad hoc signatures identify a
specific version of code, and may not preserve Keychain trust across builds.
See Apple's [code signing requirements](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)
and [Keychain access changes](https://support.apple.com/guide/keychain-access/if-a-trusted-app-asks-for-keychain-access-kyca1331/mac).
A locked login Keychain or wrong Keychain password can also cause prompts;
do not reset or broaden Keychain access.

For developers who already have a valid local Apple Development or other
code-signing identity, use `security find-identity -v -p codesigning` to
identify one; specify its exact fingerprint to the build script via
`MAIN_SIGN_IDENTITY=<fingerprint> scripts/build.sh`. Alternatively store
only that fingerprint in ignored `private/main-signing-identity` (one line).
The build rejects unavailable identities; it does not install certificates
or change trust settings. CI continues using ad hoc by default. An owner
without an identity can create a **self-signed Code Signing certificate**
through Keychain Access Certificate Assistant, not a certificate authority:
[Apple instructions](https://support.apple.com/guide/keychain-access/create-self-signed-certificates-kyca8916/mac).
Use only a certificate intended for signing this locally built app; no
automatic trust changes. After first signing, macOS may request the owner
approve that specific identity. Test closing/reopening and rebuilding with
the same persistent signer. This is a proposed remedy, not a confirmed
resolution of the owner's same-build prompt; real Mac verification needed.
Do not place keys in plaintext or use "allow all applications".

## Everyday-client follow-up: preferences and local history

The selected Gemini model is stored in the encrypted local profile. In
Settings the owner may explicitly enable loading the already saved device
Keychain key when choosing Gemini or reopening MAIN with Gemini selected.
This is credential retrieval only: it never authorizes or sends a request.
Free-tier consent is still per session and default off. Deleting the saved
key turns off auto-loading. No plaintext secret or remote billing changes.

The history button works with Gemini as well as local and ChatGPT modes.
Manual save continues to use the established encrypted profile archive.
Optional automatic saving is OFF until the owner enables it in History.
Once enabled, after a completed ordinary answer MAIN updates one local
archive entry per conversation rather than appending duplicates. It excludes
local operations, failed answers, private mode and memory-personalized
responses; no archive is automatically restored into cloud context.
The archive is bounded by the existing 30-day, 20-dialogue, 4 MB limits.
If the limit is reached, MAIN reports the failed save rather than silently
discarding another entry. Gemini archives belong to the local profile, not
an API key; they remain local when the owner changes key. Disable auto-save
before deleting an active conversation if you don't want a later turn to
recreate it. This is not yet a durable cross-device conversation store.
No personal profile deployment until the separate storage/signing/recovery
audit and owner approval.

This batch advances the practical one-Mac client, not M3.3 acceptance.
Use in the synthetic/nonpersonal alpha until that audit passes. The
existing search thresholds and independent test corpora are unchanged.


## Owner's audit follow-up: explicit per-send approval and independent keys

The main composer now opens a review containing the exact prepared text.
The review identifies the model and Google destination. Confirming sends
only that approved prompt; cancellation keeps the draft. Model/key/session
changes, edits, failed responses and retries cannot reuse the approval.
The per-session Free tier consent is still needed. This is not a PII filter;
the owner must omit private/sensitive content.

New ordinary profiles use a new directory-specific namespace. A saved
Gemini key from the old version can be copied only by the explicit button
in Settings. No shared legacy credential is automatically loaded or removed.
Public build tests use ad hoc mode; explicitly selected local certificate
builds pin and verify the designated requirement. Actual repeated Keychain
prompts must be evaluated on the owner's Mac after the new profile's first
authorization; do not conclude that stable signing alone solved them.


### Owner-directed adjustment: less intrusive normal conversation

After testing the review sheet, the owner requested no repeated warning
after every message. The ordinary Send/Return button now authorizes the
exact prepared request within a session explicitly consented to at setup.
The full review remains available through the eye icon; the integrated
preview ignores the older per-message review preference and no longer
exposes the setting. Key/model/session and payload binding, one-use approval,
no automatic transmission of local memory, no automatic retries and
Free-tier handling are unchanged. This adjusts the independent audit's
mandatory-review criterion at the owner's request, not the storage or
personal-data acceptance gate.

## Named chats and automatic local memory

After explicit local history save, use History to name, search, or continue
a saved conversation. Resume itself sends nothing and preserves the same
mode/registration. Next send can include up to four previous eligible
pairs; review is optional under the existing session agreement. MAIN's
local **Автопамять** switch authorizes conservative, device-only saving of
exact new user statements after any successful ordinary reply, not values
invented by Gemini. This uses no additional external request, and the
origin is visible in the journal. No auto record is passed to the cloud.
