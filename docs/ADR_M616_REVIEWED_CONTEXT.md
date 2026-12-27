# ADR M6.16 — One-shot reviewed context handoff
Status: implemented (synthetic provider tests; macOS interactive review outstanding).

## Decision
Add **Подготовить контекст** for a blank, connected cloud conversation. Search exactly
for a substring, select up to three short eligible facts, optionally enter your own
summary, write the question, inspect the exact outgoing user message, and stage it.
Nothing is sent at staging. A separate owner Send dispatches one ordinary turn.

The existing Draft.audience is a registration-specific ChatGPT permission, not a
general export grant. For Gemini and OpenRouter, saved-memory candidates are **always
empty**; the owner may type their own non-sensitive text. Imported memory is
device-only and cannot become eligible through this feature. This decision does not
change any grant, bypass consent, or dispatch a model.

For ChatGPT, eligible records are the existing current authorized confirmed rows:
ordinary fact/preference only, exact destination audience, owner, connected and
unblocked, no queued/derived/structured/sensitive/device record, no expired review.
Query is mandatory, only exact literal candidate text is returned, limited to 12
results and 3 selected facts of at most 360 UTF-8 bytes each. No provenance fields,
IDs, previous versions, full records or source text are included in the message.
Own text and question have conservative limits and common secret/path/credential
screening; this is not a DLP guarantee. The owner sees the complete user message.

A volatile stage binds the exact UTF-8 payload to the profile, Workspace generation,
conversation, provider object, model, registration and session. The stage expires
in two minutes, is revalidated at submission and immediately before dispatch, and
is discarded on edit, reset, invalidation, profile switch or timeout. It cannot
enter the parked-chat cache, fallback route, attachment, voice, extraction or
agent paths. Selected stored-fact turns are marked as protected context, excluded
from automatic memory capture, replay, and durable history. Failed reviewed turns
do not restore the plaintext to the ordinary composer. Manual owner-typed summary
with no saved facts becomes an ordinary user turn after a successful explicit send.

## Tests/limitations
Synthetic records and scripted transport only; no real API, model, credentials,
paid calls or personal data. Portable Dialogue suite exercises exact-grant filtering,
disabled memory, queue, stale scope/generation/expiry, no review-time requests,
edited draft, session switch, revocation before dispatch and absence from archives.
Mac Swift Testing covers the MainApp manual OpenRouter path with mock
transport. Actual macOS view interaction and live provider acceptance still need
verification. This is intentionally not an automatic external memory pipeline, nor
a replacement for per-provider permissions.
