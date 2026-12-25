# Isolate oversized memory embeddings (M3.3)

2026-12-25. Synthetic development data only. The previous encoder path
discarded all cached vectors after any document-batch rejection. This
downgraded even unrelated short records to lexical-only search.

## Reproduced with the actual public, pinned runtime/model

Ollama 0.40.25 Linux AMD64 archive SHA-256
`48dae470e2cf4a5d42d36dcf8a9364facef4bd277bf2a7a5e7518a9991d4ef99`;
EmbeddingGemma manifest SHA-256
`85462619ee721b466c5927d109d4cb765861907d5417b9109caebc4e614679f1`.
All model layers verified by the existing downloader. Local-only process,
cloud disabled, loopback, no credentials. With truncate=false and num_ctx
2048, a short synthetic Russian sentence returned one normalized vector;
a legal-size record containing 800 repeated astronaut grapheme clusters
and a batch mixing the two returned HTTP 400 with the exact error
`the input length exceeds the context length`.
[Runtime source for the pinned release](https://github.com/ollama/ollama/blob/v0.40.25/server/routes.go).

## Fix

- Recognize only that confirmed input-length rejection, not arbitrary 400s
  or malformed vectors. Isolate a rejected batch into individual documents,
  with at most eight additional requests per search. A single-document
  length failure is memoized only in the current volatile owner/mode/
  audience/session/revision scope.
- Valid documents keep their vectors; unindexed documents retain their
  existing lexical search path. Do not truncate silently or create a
  synthetic vector. An oversized query uses lexical search this time but
  retains validated document vectors for the next query.
- Check authorization freshness and cancellation after the failed batch,
  before and after each retry, and before returning. Other provider errors
  still clear vector/cache-failure state and fall back. Changes, deletion,
  scope change, revocation and expiry invalidate affected cache entries.
- Search completeness remains measured by actually indexed records, not
  the presence of any vector. This is not a guarantee of generator context
  length or of complete semantic retrieval.

## Verification

Five new scripted transport tests: predecessor failed 11 assertions.
Candidate passed 5/5, plus actual local pinned model test: a two-record
profile retains one real valid vector, retrieves the short fact, and
then retrieves the long fact lexically without abandoning the valid
cache. All 6/6 passed in a signed Swift 6.4.2 Linux portable run (real
model scenario 9.619 seconds including model startup). The Linux adapter
uses scalar dot and loopback HTTP; native macOS/Accelerate, security
acceptance, and the historical retrieval gate are not established by this
test.

Optional reproduction in an isolated synthetic workspace with the
verified Ollama runtime and model already serving localhost:11438:

```sh
MAIN_DOT_LIVE_OVERFLOW=1 python3 scripts/dot_portable_hybrid.py --recovery-tests
```

Without the environment variable, only scripted tests run. Normal native
test runs do not contact a model for this test. Never use a real profile.

The previous native run (2176802, run 51748309417) was cancelled before
allocation on its first attempt; its single free retry passed (225/225
tests, signed build/restart, see release readiness). This follow-up is
separate and awaits its own native check.

## Opened regression diagnostic

The actual pinned Linux hybrid produced all 108 historical predictions
and its local hybrid test passed. Scoring those complete predictions
gave 64/108 exact, 62/90 recall (68.89%), 62/70 positive precision
(88.57%), 62/84 overall precision (73.81%), 22/36 empty (61.11%).
The portable invocation as a whole also ran unrelated cloud-path tests:
four assertions failed because the adapter intentionally excludes cloud
routing. The adapter now explicitly runs only the local hybrid suite for
model experiments, and the scripted recovery suite for recovery checks.
This is **not** a native or independent acceptance pass.

With the corrected runner, the opened third development corpus completed
48/48 exact, 36/36 relevant records, 20/20 empty, no false rows, on
the actual pinned local model. This also covers the previous inflected
count regression fixed at 2176802. The historical gate remains failed.

## Next correctness check

The preceding generator payload was limited to the first 360 characters of
each selected record, even when ranking and slot verification used
evidence at the end of a much longer record. A retrieval ID can therefore
be correct while the generator receives no supporting fact. The subsequent payload safety correction is documented in
[DOT_PAYLOAD_SAFETY.md](DOT_PAYLOAD_SAFETY.md). Its live-test expectation
now requires the lexical result to remain a local source card rather than
forward clipped memory. Do not equate retrieval-ID metrics with answer
correctness.

The follow-up payload-safe candidate 71dabf8 was separately rerun against
the actual pinned Linux runtime: 6/6 passed in 5.346 s. The long row is
found lexically and exposed only as an authorized local source card.
The later search-coverage candidate retains this behavior; its new live
coverage assertion awaits native testing.

## Native confirmation

Native run 51770778522 (cbd7012, job 160056130185) actually passed the opt-in live embedding suite: 7/7 in 4.877 seconds, EMBEDDING_RECOVERY_NATIVE_OK. Signed build/restart passed.
