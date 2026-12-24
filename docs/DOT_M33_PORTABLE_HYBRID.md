# M3.3 real local hybrid diagnostic (Linux)

Candidate `043ad7a6d144acbed800197ff1248ce75869359e`, ranking code frozen before the new corpus in `6daa5fa281b46f562ba4ff1e169e4901d5066d0c`. The 72-query first-person synthetic corpus was published in `2113b5d8aca4c6b2bb8a812136dd0fdc3e888f25` before inference. It was authored by this developer, not by an external reviewer, and compound questions revisit some single-question facts. It is prospective diagnostic evidence, not sufficient independent release acceptance.

Official Ollama 0.40.25 Linux AMD64 archive SHA-256 `48dae470e2cf4a5d42d36dcf8a9364facef4bd277bf2a7a5e7518a9991d4ef99`; official macOS archive SHA-256 `156f23311c9c6fe4c103f9f8dcbb9333856993d670991ab77205cfe23eadd988` verified separately. Local server bound to 127.0.0.1:11438, cloud disabled, no credentials. Manifest and every layer passed the original pinned checks. Model `embeddinggemma:300m` reported exactly digest `85462619ee721b466c5927d109d4cb765861907d5417b9109caebc4e614679f1`; an actual query yielded 768 components and norm 0.9999999983. Runtime and test run in the same isolated shell. CPU only.

| Corpus | Positive precision | Overall precision | Recall | Correct empty | Exact |
|---|---:|---:|---:|---:|---:|
| Historical 108 | 87.84% | 73.86% | 72.22% | 22/36 (61.11%) | 67/108 |
| First-person 72 | 100% | 93.94% | 95.38% | 20/24 (83.33%) | 65/72 |

Both runs executed the actual candidate Swift memory search and ranker with real embeddings (asserted `usedVectors` for every ungated query). Linux uses a scalar dot product instead of Accelerate, direct synthetic record snapshots rather than signed mutations, and a loopback-only transport adapter; it retains the local question gate but excludes cloud/provider actions. Each complete run was scored separately; clarification is not an empty reply. Historical metrics exactly match the original baseline and show that lexical robustness alone does not improve the prior hybrid corpus. First-person results meet precision and recall but fail empty threshold. No release gate is closed.

Seven first-person mismatches include grammatical color form, naming alias plus feeding property, conjunction with `чём`, donor unknown despite gift known, unrelated cat vs turtle, unrelated soup vs dessert, and third-person grandfather's activity incorrectly returned for the owner's activity. These are development diagnostics now; do not retune and relabel this corpus as independent acceptance. The old frozen corpus and thresholds have not been changed. Next release gate needs a separate untouched corpus with explicit subject/property distinction and non-overlapping compound prompts.

Reproduce using the pinned Swift Linux 6.4.2, verified running model, and `python3 scripts/dot_portable_hybrid.py`; in a container with independent sandboxing, `--disable-sandbox` is supported for SwiftPM. Native verification in Actions run 51676851071 is separate. All material is synthetic.
