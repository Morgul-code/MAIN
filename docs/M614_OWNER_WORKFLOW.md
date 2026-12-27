# M6.14 — local engineering thinking and a quicker migration

M6.14 extends the [M6.13 owner workflow](M613_OWNER_WORKFLOW.md).

## Routing a new chat
Settings → Умный выбор для нового диалога. Deterministic intent and complexity
classifier; route policy defaults off. Explicitly enable the policy and
nonpersonal free-cloud permission for a free cloud recommendation. Unknown or
protected input stays local. The owner reviews the recommendation; applying it
rechecks the exact prompt, profile, conversation, current credential session,
model inventory, cost and budget. Only a genuinely empty current chat with
no parked temporary history may change; exact text becomes a draft. **It is not
sent automatically.** Prior history and memory are never transferred.

## Real local engineering review
Settings → Инженерный контур → Локальный обзор. Once the owner has selected a
directory, project and file, choose a bounded source excerpt. Preview the exact
payload and explicitly analyze through the selected pinned local Ollama model.
The reviewer checks the current source/digest and verified installed model pin,
then uses one bounded local request, zero cloud, zero tools, zero retries and no
model downloads or runtime start. If Ollama is unavailable, the preview remains
available without analysis. Results are advisory (explanation, risk, test ideas);
no write, shell, actual test or patch execution. Separate session-only engineering
token telemetry, cleared on profile change. [ADR](ADR_ENGINEERING_LOCAL_ANALYSIS.md)
Real model generation
has not been verified by the mock-only acceptance.

## ChatGPT memory migration
Open Память → Импорт из ChatGPT and select up to four extracted JSON files;
64 MiB per file, 128 MiB total, bounded candidate preview, newest exact facts
deduplicated across selected parts. Filter by category/text, select all visible
permitted candidates, clear the visible selection or all selections. The user
still approves the actual save; denied categories cannot be bulk-selected,
no original records overwritten, no model/network, no assistant-message or
attachment import. Counts beyond the preview limit are explicitly reported.
Other file parts can be processed in a separate import.
