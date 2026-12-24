# MAIN · independent M3.3 experiment (Dot)

Branch: `dot/m33-independent`. Base: `82d584cdce036e940c62e90e90c45b7a3e97d43e`.

Only synthetic data. No cloud accounts, paid APIs, user profile, or M4 work. Do not merge simply because a unit test passes; the original frozen acceptance outcome is negative and remains historical. This experiment intentionally changes the ranked evidence selection; the old freeze hashes must not be overwritten.

## Experiment 1: complete evidence groups

The four-record cap previously applied after concatenating the primary hits from all clauses and optional hits. A name-binding lookup contributes two required hits. Two such early clauses can exhaust the cap even if a later clause requires only one hit; deduplication can leave a partly represented lookup. The candidate selects the complete set of clause groups maximizing the number of represented clauses, preferring fewer distinct records and then earlier clauses on ties. Linked name/property pairs are atomic in group selection. Supplemental evidence only fills remaining space for selected clauses.

The existing lexical scoring, vector scoring, thresholds, permissions, ambiguity checks, and four-record cap are unchanged. This is a coverage invariant, not a claim that retrieval becomes correct for all paraphrases. It does not broaden permissions or resolve the benchmark's pronoun ambiguity.

## Tests

- Unit tests for capacity, complete alias pairs, shared evidence, duplicates, deterministic order, and three independently ranked clauses.
- Native test and release-build workflow is scoped only to this experimental branch. It uses standard macOS ARM64 runners and skips private repositories so the branch cannot consume private-repo billed runner minutes. No cloud model/account is used; `--check-restart` is a synthetic app-entry check, not an interactive GUI playtest.
- Baseline CI: https://github.com/Morgul-code/MAIN/actions/runs/51594870276
- Commands on a Mac: `scripts/test.sh --no-parallel`, `scripts/build.sh`, `scripts/check_restart.sh`.

## Next gate

Compare baseline vs candidate on the old M3.3 corpus as regression only. Then freeze and evaluate a fresh independent first-person synthetic corpus with precision >= 85%, recall >= 90%, valid empty responses >= 90%, plus redaction/revocation tests. Keep distinct the retrieval metrics and answer-generation correctness. Do not claim hybrid metrics without a pinned local model run. Do not accept M3.3 or begin M4 until the target is met and privacy/recovery checks are independently validated.
