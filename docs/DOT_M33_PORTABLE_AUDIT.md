# M3.3: portable retrieval diagnostic

Candidate: `a8bedec386513ac4ac80f45a8d3eac072e9c5351`.

The native CI job was cancelled twice before runner assignment (run 51666779672). This did not produce any native test result. To separate search logic from macOS availability, an isolated Swift package was compiled and executed on Debian 13 x86-64 using the official Swift 6.4.2 release. The release signature verified with the Swift 6.x release signing key (expired at verification time, issued while the release signing key was valid). No model, account, personal data or paid compute was used.

## Results

| Diagnostic | Expected hits | Returned hits | Matching hits | Correct empty |
|---|---:|---:|---:|---:|
| Published M3.1 retrieval set | 43 | 43 | 43 | 10/10 |
| Published M3.1 second set | 43 | 43 | 43 | 10/10 |

Eight Swift Testing test functions passed: three diagnostic functions (100 published queries plus two earlier failure cases) and five deterministic-inflection tests, including no unrelated-object preference match and device-only evidence filtering. Both 50-query cases emitted zero discrepancy lines. This is retrospective lexical retrieval evidence, not independent M3.3 hybrid acceptance.

## Scope and reproducibility

The temporary package compiled the candidate's actual RussianInflection, SearchTerms and MemoryRanker sources unchanged, plus Foundation-only MainDomain types. The retrieval selection and authorized-row filtering from PersonalContext were retained; command routing, provider checks, cryptographic record creation, persistence, framework integration and embedding computations were deliberately excluded. Synthetic records were constructed through an in-module fixture initializer instead of signed mutations. The existing diagnostic corpus and new inflection tests were run with the isolated adapter. Consequently the test does not certify full privacy/security, the macOS binary, or the real embedding path.

Official toolchain: https://www.swift.org/install/linux/debian/13/ (Swift 6.4.2, x86-64). Native regression and the frozen M3.3 hybrid gate remain open. No original benchmark files or thresholds were changed.

Reproduce with `python3 scripts/portable_retrieval.py` on a Linux host with Swift 6.4.2 installed. In an already isolated container where SwiftPM's nested sandbox cannot start, pass `--disable-sandbox` to the script. The reproducible script was rerun from a fresh temporary package: 8/8 test functions passed; the two exact-match diagnostic assertions passed.
