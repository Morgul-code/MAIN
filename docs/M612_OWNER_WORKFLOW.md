# M6.12 — independent work and local operational controls

M6.12 extends [M6.11](M611_OWNER_WORKFLOW.md), retaining the free-only
OpenRouter and separate durable budget boundary.

## Chats and model usage
- In work pair, each pane persists its own OpenRouter ordinary history and draft
  when encrypted pair archive is enabled. Same profile, exact prior saved key
  and lane proof required. Rechecking the same free model is necessary before
  dispatch; retired model remains readable without sending.
  [Archive verification](ADR_OPENROUTER_WORK_PAIR_ARCHIVE_V2.md).
- Model budgets now also display passive *session-only* counters for local
  Ollama, Gemini and ChatGPT plan usage. Counts are actual response metadata
  when returned, otherwise explicitly unknown. They do not replace provider
  quotas, OpenRouter durable budgets, or account billing.
  [ADR](ADR_M612_PASSIVE_PROVIDER_USAGE.md).

## Local autonomy, no token cost
- `Установи приоритет задачи «Название»: высокий` (обычный / низкий).
- `Установи срок задачи «Название»: 21.01.2030 18:30 МСК`.
  Both commands select one exact local record, request owner approval, then
  verify the committed field and receipt. No model or external service needed.
  [Limits and syntax](M612_EXACT_PRIORITY.md).
- Observation dashboard can optionally perform a bounded local task/plan refresh
  while open and active. Default off; stops on permission/profile changes,
  inactivity, failure or attempt cap; no external polling and no LLM.
  [ADR](ADR_M612_FOREGROUND_OBSERVATION.md).

## Engineering
Settings → Инженерный контур now distinguishes **Локальный обзор** from
**Симуляция поручений**. Select one logical project and one actual directory using
the system picker, then manually browse bounded metadata and read a chosen
safe text file. Symbolic links, sensitive file names, changed inodes and stale
scope are refused. No path, source text or authority is persisted; no write,
terminal, network or model operation. [ADR](ADR_ENGINEERING_READ_INSPECTOR.md).

The separate simulation tab gives encrypted, recoverable job checkpoints but
never claims real code execution. Actual edit approval and testing remain later
work. Native macOS tests/physical UI and real API key acceptance still required.
