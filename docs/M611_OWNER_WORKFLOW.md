# MAIN M6.11 — owner workflow and next-stage limits

M6.11 integrates the M6.10 budget, observation, pair, and typed engineering
foundation, extending them with owner-facing previews. See [M6.10](M610_INTELLIGENCE_FOUNDATION.md).

## Start with OpenRouter
Follow [M6.9 setup](M69_OPENROUTER_START.md): enter the personal API key in
the app (never in terminal history or chat), save in Keychain, verify Free and
choose a currently verified model. The latest diagnostics distinguish provider
reported allowance/usage from MAIN's separate counters. Expired catalog can be
refreshed without sending the draft or invoking a model. Retired model selection
is preserved but blocked until explicit change. No automatic paid route.
See [quota ADR](ADR_OPENROUTER_QUOTA_DIAGNOSTICS.md).

## Additional capabilities
- Settings → Лимиты моделей: independent personal/engineering ceilings.
- Settings → Подбор модели: recommendation based on current verified inventory,
  workload, privacy, context and budget. Explicit choice only; no automatic send
  or history transfer. Engineering recommendations open the work pair.
  [ADR](ADR_M611_ROUTING_ADVISOR.md).
- Settings → Наблюдение / Gmail and Calendar panels: explicitly enable the
  metadata-only observation source and process the existing read-authorized
  cache. No new service queries or model costs; unavailable data is not invented.
  [ADR](ADR_M611_OBSERVATION_CACHES.md).
- Settings → Инженерный контур: dry-run plan, bounded steps, encrypted durable
  checkpoints, explicit confirmation and reconciliation. Fictional preset only:
  no actual coding, shell, file access or execution. [ADR](ADR_ENGINEERING_DRY_RUN_HOST.md).
- Chat: exact project inspection and imported text-copy excerpt, or explicit
  local Autopilot analysis of one selected item. No cloud transfer.
  [Commands and limits](M611_SCOPED_PROJECT_READ.md).

## Not yet accepted
No live OpenRouter key, personal cloud data or physical microphone was used in
testing. The M3.3 independent memory retrieval quality gate remains open.
Routing recommendation is not universal autonomous routing; non-OpenRouter
provider cost accounting is not yet unified. Observation is owner-triggered
against local or already-loaded authorized caches, with no background
notification or cross-source automatic action. The engineering host is
simulation only; real execution requires a later explicit scoped implementation.
Native macOS CI for the exact release commit is required before recommending
this candidate as the daily build.
