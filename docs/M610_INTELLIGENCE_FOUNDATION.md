# M6.10 — Intelligence foundation
This builds on the native-green M6.9 OpenRouter release candidate. No real API key,
account, personal dataset, paid inference, or external write is used in acceptance.

## Owner workflow
- See [OpenRouter setup](M69_OPENROUTER_START.md). The catalog is free-only; stale
  catalogs require an explicit refresh. Local fallback remains available.
- Settings → Limиты моделей: independent personal and engineering daily/monthly
  application counters and limits. These do not replace provider quotas. Engineering
  cloud is initially disabled. OpenRouter chat and tool proposals check the durable
  budget before network calls; unmatched reservations are conservatively retained.
- The split workspace can use independent OpenRouter sessions and free model
  selections with the same saved profile key. Explicitly enable engineering cloud
  in settings before dispatch. Ordinary lane history is isolated; OpenRouter lane
  history currently remains in RAM, not in the persisted pair archive.
- Settings → Наблюдение: explicitly enable the local tasks/plan source, then refresh.
  This creates a permission-filtered, encrypted metadata journal and deterministic
  attention view. Acknowledgment records processing, not task completion.
  No background polling, token consumption, automatic notifications or external
  actions. Disable removes the source's retained events.

## Design decisions
- [Model routing / separate budgets](ADR_M69_MODEL_ROUTING_BUDGET.md).
  The pure routing policy supports capability/complexity/privacy/cost selection;
  this release enforces OpenRouter's selected free route and budgets, not universal
  automatic selection or billing across all other providers.
- [Observation and Attention](ADR_M69_OBSERVATION_ATTENTION.md).
  Other adapters are typed or listed as disabled; live external observation and
  scheduled cross-source analysis are not yet enabled.
- [Independent OpenRouter pair](ADR_OPENROUTER_WORK_PAIR.md).
- [Engineering job foundation](ADR_ENGINEERING_JOB_FOUNDATION.md).
  The bounded coordinator represents checkpoint/reconciliation, capability scope
  and budget interfaces, not an actual shell or source-file executor. No hidden
  screen, keyboard, or microphone monitoring.

The four stages remain distinct: observation collects authorized facts; attention
scores deterministic urgency; thinking is invoked only by explicit orchestration;
action follows existing permission and approval boundaries.
