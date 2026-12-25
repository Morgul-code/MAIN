# Private reviewer-run synthetic acceptance

This runner enables genuinely unseen evaluation; it does not certify
independence of labels or make the app production-ready. Preserve the
historical M3.3 corpus and original targets.

1. Use a separate **clean checkout** of the candidate branch on Apple
   Silicon macOS with compatible Xcode/Swift. Record the full commit from
   `git rev-parse HEAD`. A separate reviewer authors/checks synthetic
   records and labels after freezing that candidate. Do not give the
   developer questions or labels until evaluation is complete.
2. Keep the synthetic review file outside the repository. No personal
   records, credentials, actual accounts or API keys. Prepare distinct
   invented profiles and run each separately. Format (tiny illustration,
   not enough rows to validate):

```json
{
  "author": "Independent synthetic reviewer",
  "candidate": "<40-character frozen git commit>",
  "facts": ["Синтетическое занятие по керамике в среду."],
  "cases": [
    {"q": "Когда у меня занятие по керамике?", "ids": [0], "group": "single"},
    {"q": "Сколько стоит занятие?", "ids": [], "group": "missing"}
  ]
}
```

Indices zero-based. Each file requires 30–200 distinct synthetic facts,
40–250 distinct questions, at least 12 single (one relevant row),
8 compound (2–4 relevant rows), 10 missing (topic exists but requested
information absent), 10 unseen (unrelated or unrecorded topic).
Missing/unseen have empty IDs. Include wrong owners, predicates, aliases,
hypothetical/obsolete values expressed in text, negation, and paraphrases.
Verify entailment, not just common words, and hash before running.

3. The separate reviewer runs locally with the pinned public runtime
   and model; no cloud inference. If port 11438 is in use, the script
   refuses rather than stopping the existing runtime. Do not supply
   credentials or an existing MAIN profile.

```sh
CANDIDATE="$(git rev-parse HEAD)"
DATASET="$HOME/synthetic-main-review.json"
HASH="$(shasum -a 256 "$DATASET" | awk '{print $1}')"
# Schema + exact hash, no inference (also works on Linux).
python3 -B scripts/dot_native_hybrid.py --review-dataset "$DATASET" \
  --candidate "$CANDIDATE" --sha256 "$HASH" --validate-only
# Native Apple Silicon evaluation; local output only, must not exist yet.
python3 -B scripts/dot_native_hybrid.py --review-dataset "$DATASET" \
  --candidate "$CANDIDATE" --sha256 "$HASH" --output "$HOME/main-review-result.json"
```

The Python scorer reads labels locally; Swift receives a private temporary
file containing only questions and facts, not expected IDs/labels. Actual
MemorySearch and original pinned EmbeddingGemma are used. Runtime and query
inputs are disposable. A clean checkout is required to prevent unrecorded
code changes; output must be outside the repository. Result JSON includes
actual prediction IDs, clarifications, latency, candidate/data/model hashes
and aggregate scores, no fact or question text. No external publication.
Malformed/incomplete logs fail, never a partial pass.

Gate requires positive precision >=85%, recall >=90%, correct empty >=90%,
and separately overall precision >=85%. Clarification is **not** a correct
empty answer. The original frozen corpus and thresholds do not change.
A failed metric run writes its result and exits nonzero. A numerical pass
does not establish independence; the runner explicitly cannot verify that.
Share aggregate results with the developer first, not the corpus. Once
opened, a corpus is regression, never unseen again.

Normal CI now also executes a 12-question smoke through the label-free
external-file route using a previously opened synthetic dataset. This
smoke is explicitly marked non-independent and cannot pass this gate.

## Verification status

Four Python unit-test groups passed on Linux: manifest and query-only input,
invalid schema/labels, complete log strictness, overall vs positive precision
and clarification exclusion. Native external-file smoke must still run
before claiming end-to-end harness confirmation. No independently authored
corpus has yet been supplied or scored.

Clean checkout at 7ae1a86231944ceaa14d9ba2b2a377655e0d350a: reviewer CLI `--validate-only` accepted synthetic 30-fact/40-case fixture with SHA256 `84fd7cfc2048d20bbcabb7b9edec229b77809492f17f3c2ec7e79d5bd728e3d4`. All four unit groups passed again. This is format validation, not native inference or independent labels.

Native external-file smoke [run 51719673396](https://github.com/Morgul-code/MAIN/actions/runs/51719673396), commit da69c7153bead31fceeb65f3bd9b829c59d9cc9f: 12/12 exact, 6/6 relevant, 6/6 empty, real pinned EmbeddingGemma. Query-only staging worked; output reported `gate_passed: false` and `independence_verified_by_runner: false` as intended for an opened corpus. Median 0.928 s/query, initial indexing 40.680 s in this native CI test; not a physical MacBook measurement. Actual reviewer CLI validation remains verified, but a newly independently authored corpus has not yet been run.

## Portable private preflight (not native acceptance)

A reviewer can now run the same query-only evaluation on a Linux cloud
computer using the already verified local runtime and model. This avoids
needing the owner's physical Mac for the preliminary independent review.
It checks the exact clean commit and corpus hash, requires the dataset
and output outside the checkout, and rejects incompatible trace/recovery
flags. The Swift process receives only facts and query strings; raw test
logs are not printed in private mode. `gate_passed` and
`native_acceptance` are **always false**: portable precision and recall
are useful diagnostics, not the native gate or proof of independence.

With pinned Ollama 0.40.25 and EmbeddingGemma:300m manifest
`85462619ee721b466c5927d109d4cb765861907d5417b9109caebc4e614679f1`
serving only on loopback `127.0.0.1:11438` with cloud disabled:

```sh
python3 -B scripts/dot_portable_hybrid.py --review-dataset "$DATASET" \
  --candidate "$CANDIDATE" --sha256 "$HASH" --validate-only
python3 -B scripts/dot_portable_hybrid.py --review-dataset "$DATASET" \
  --candidate "$CANDIDATE" --sha256 "$HASH" --output "$OUTPUT"
```

Only in an enclosing isolated sandbox may the existing
`--disable-sandbox` adapter option be passed. Three portable input/clean
checkout tests and four existing corpus/scoring tests pass. Actual
opened-format private preflight completed on exact clean candidate
`76cf98d0148845a7b77f0a6dfbf2f51688b2dd38`. External temporary fixture
repackages the already opened third corpus (42 facts,48 questions,
20 single,8 compound,20 negative split into two format groups), SHA256
`5718f8ad49a98b33fe8aa2e252ab66378a50eaabb8b252cb2a7685dacbc983a9`.
Schema validation and real isolated pinned EmbeddingGemma passed: 48/48
exact,36/36 relevant,20/20 empty,zero false. Private local result had
only metrics/indices/latency/hashes (no question or source strings),
mode `portable-review-preflight`, `gate_passed=false`,
`native_acceptance=false`. This is not a fresh independent test. A
genuinely unseen external corpus remains outstanding. Do not copy real
data to this runner.
