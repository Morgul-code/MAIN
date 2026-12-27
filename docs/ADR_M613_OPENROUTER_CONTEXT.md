# ADR M6.13 — bounded ordinary-context planning

## Context

A verified free model may advertise a smaller context than other models.
Previously the chat selected historical pairs against a 12k-byte ceiling
by skipping a large recent pair and retaining older small pairs, and the
transport could then reject the still oversized payload. This caused
inconsistent recall and avoidable failed requests. The system Persona,
free price guard, current-profile/session/model binding and no-personal-
memory rule must not be weakened to save tokens.

## Decision

1. Dialogue hands the planner only the last four eligible complete ordinary
   user/assistant pairs from the exact selected model, account and session
   plus the latest explicit user input. Local operations, receipts, tool
   results, protected/archived-local answers, memory context, attachments,
   withheld/failed responses and suspected credentials remain excluded.
2. OpenRouterContextPlanner validates the complete alternating sequence
   before trimming. Disallowed role structure, memory envelope markers,
   attachments and unsafe text cannot become acceptable by removal.
3. Preserve the existing 12,000-byte history boundary (128-byte allowance
   per historical pair). The explicitly sent current question can stand
   alone up to the existing 32k-byte provider bound. Try the entire suffix;
   if either history or context bound fails, remove exactly the oldest
   user/assistant pair. Never truncate a message, reinsert an old pair
   after discarding a newer one, summarize by LLM, read new memory or add
   context from another account/model/provider.
4. Context estimate is the serialized outbound JSON size in UTF-8 bytes
   plus 256 as chat-template margin. This is a conservative byte-based
   approximation, not a provider-tokenizer guarantee. Reserve 2,048 output
   tokens when possible; only after all older pairs have gone can the
   cap shrink (minimum useful output budget 128). If Persona and latest
   question cannot fit with that minimum, reject before reservation or
   network. Full provider-neutral Persona stays identical.
5. The final request is serialized once by the existing authenticated
   request builder. Its actual body size plus margin and exact max_tokens
   become the durable budget reservation. The original verified-free
   max-price/routing guard and one-dispatch contract remain unchanged.
   Tool proposals use their separate existing single-goal path; no history
   is added to them.
6. The read-only lastContextReport exposes supplied/included/omitted pair
   counts, estimated input and reserved output, and catalog context size.
   It contains no text, model output, IDs from the conversation or keys,
   and is only visible for the same provider session and selected model.
   It reports preparation, not successful delivery. User UI should label
   it as the last prepared ordinary request; no additional confirmation
   prompt is needed.

## Cache

Existing time-limited, verified model catalog already avoids repetitive
metadata calls. No new cache is justified for this task. Responses and
personal/context material must not be cached for reuse by a different
request or provider. No new inference/network calls, paid model fallback
or retries introduced.

## Verification

Portable actual OpenRouter transport and routing/budget tests include
four new tests: oldest-pair removal with exact Persona/latest message,
no resurrection of an older pair, malformed or too-small context refusal
before reserve/network, and output shrink only after all historical pairs
are removed. 18 tests passed on Swift 6.4.2 including exact final reservation assertion. An additional portable suite passed 10 tests, including actual Dialogue mock verifying a local receipt never leaves the device and a large recent pair cannot revive an earlier small pair. Native integration awaits
the macOS runner. Synthetic data only.
