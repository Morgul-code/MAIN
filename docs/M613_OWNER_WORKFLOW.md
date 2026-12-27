# M6.13 — model continuity and observation expansion

M6.13 builds on [M6.12](M612_OWNER_WORKFLOW.md).

## OpenRouter
The saved free model ID is encrypted in the local profile and bound to the exact
saved credential using domain-separated HMAC. Startup performs no network call.
Refresh the free catalog before sending; an unavailable prior selection stays
blocked until explicit choice. Verified model switches park ordinary drafts and
history in independent same-key/profile/model buffers, without hidden eviction.
Encrypted old-model archives may be read but not replayed through another model.
[ADR](ADR_OPENROUTER_SAVED_MODEL_PREFERENCE.md).

The context planner preserves the latest user text and the MAIN persona, removes
only complete oldest ordinary pairs when context is too small, and reserves
bounded output before dispatch. It never sends local memory, tool receipts,
files, or a different model's history. Metadata-only diagnostics report omitted
pairs and the conservative estimated token reservation. It refuses to dispatch
when even the current request cannot fit. [ADR](ADR_M613_OPENROUTER_CONTEXT.md)

## Local observation and GitHub
- `/внимание` displays a bounded summary of current opted-in local task/plan
  signals; `/внимание обновить` explicitly recomputes that source. No LLM,
  new service query, automatic acknowledgment or task mutation.
- Services → GitHub: explicitly enter a public owner/repo, manually query only
  fixed official API endpoints (repository, first issue and PR pages). No tokens,
  private repositories, redirects, write operations, polling or automatic
  pagination. Optional separate encrypted metadata observation.
  [ADR](ADR_M613_GITHUB_OBSERVATION.md).
- Observation dashboard: separate opt-ins for structured university, training
  diary and goal records. Only fact-supported deadlines, complete-formula
  grade-risk and known diary gaps; no claims about real-world activity/health,
  no finance or personal notes, no cloud. [ADR](ADR_M614_LOCAL_DOMAIN_OBSERVATION.md).

## Engineering
The real scoped file viewer now supports prepared replacement text and complete
byte-aware diff preview, verified against the exact selected file at creation
and owner recheck. The safe editor deliberately DOES NOT modify a file:
ordinary atomic rename cannot guarantee a compare-and-swap against a concurrent
noncooperating editor. No shell, network, model calls or actual code change.
[ADR](ADR_ENGINEERING_PATCH_PREVIEW.md).

Native build, restart, real model key and physical UI acceptance are distinct.
The exact M6.11 native build was verified; later candidates require their own CI.
