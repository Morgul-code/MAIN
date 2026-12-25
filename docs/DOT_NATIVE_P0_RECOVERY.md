# Independent macOS verification and recovery hardening (2026-12-25)

## Verified predecessor

[Native run 51687163267, attempt 2](https://github.com/Morgul-code/MAIN/actions/runs/51687163267/attempts/2),
job 159784091794, tested 0e371de9b9c092fbe764f064bd620f67087eb5bb.
Xcode 27.2 on hosted arm64 macOS. 188 tests in 39 suites passed. Release
bundle, local signature verification, isolated two-process creation and
restart (M1 and M2, including Keychain, task, memory, preferences, cancellation
and four modules) passed. Original baseline on the same runner failed 4
issues in 159 tests. The baseline step is diagnostic and intentionally
continue-on-error. No actual user account or private profile was used.

Pinned Ollama 0.40.25 and EmbeddingGemma:300m, actual native retrieval:

| Dataset | Exact queries | Relevant retrieved / expected | Positive precision | Overall precision | Correct empty |
| --- | ---: | ---: | ---: | ---: | ---: |
| Historical frozen M3.3 | 65/108 | 64/90 (71.11%) | 64/72 (88.89%) | 64/87 (73.56%) | 21/36 (58.33%) |
| First development | 72/72 | 65/65 | 100% | 100% | 24/24 |
| Second development | 56/58 | 42/44 | 100% | 100% | 24/24 |
| Third development | 48/48 | 36/36 | 100% | 100% | 20/20 |

Development datasets combined: 176/178 exact, 143/145 relevant, zero false
rows, 68/68 correct empty. They have been opened during development and
are regression evidence, not independent acceptance. Historical result
differs slightly from portable result (one additional false row).
Historical recall and correct-empty gates remain failed; overall precision
also fails the safety bar. CI green means the experiment executed,
not that the historical acceptance gate passed. No dataset label or
acceptance threshold was changed. Do not enter real private data or
claim M4 authorization based on this run.

## Candidate recovery fix and operation-status integration

Static diagnosis: normal backup rotation reads the previous latest archive
before it attempts to validate ciphertext. A regular file larger than the
64 MiB limit throws .damaged before rotation can preserve the older good
generation and recreate the latest from an authenticated live store. A
short damaged ciphertext already takes the intended non-rotation path.

The candidate introduces a checked regular-file size helper. Rotation
skips an oversized regular file, preserving the previous generation.
The authenticated snapshot, deletion fence, legacy validation, sealed
fresh backup validation and atomic protected write remain required.
Non-regular paths and unexpected filesystem failures still abort. Normal
restore and preview still reject oversized input. Streaming bounded read
guards against growth after the initial size check.

New native test exercises real oversized sparse file, missing deletion
journal (backup must fail without modifying either archive), recovery with
the authentic journal restored, preservation of the old archive bytes, and
restoring the new archive without resurrecting a deleted record.
This is pending native execution, not a claimed passed test.

The same next native run also includes the operation status implementation
in 167e52885176c75460f04fb1883cc28dbe89d0cc. The isolated portable tests
and syntax check described in DOT_P0_OPERATION_STATUS.md already passed;
full native integration and restart must be checked on the new commit.

No baseline or main branch modification, no paid runner, real profile,
account access, or remote action.

Portable Foundation probe on signed Linux Swift 6.4.2 (actual helper methods
copied unchanged into an isolated synthetic struct): multi-chunk 2 MiB + 19
byte read preserved all bytes; 64 MiB + 1 byte sparse file rejected; symbolic
link rejected as non-regular. All three passed. This does not establish
encrypted archive rotation, witness verification or native recovery.

## Native P0 verification, 04:00 MSK

[Run 51693850631](https://github.com/Morgul-code/MAIN/actions/runs/51693850631), job 159798600999, tested `efafe9faa318cf56c91e8d57b856a8b4b22855de`. 194 tests in 40 suites passed, including `oversizedLatestCanBeRepairedOnlyWithVerifiedLiveHistory`, `ambiguousOperationStatusDoesNotReachProvider`, and the OperationStatusTests suite. Signed release build and two-process synthetic restart passed. The pinned real native model results reproduce the predecessor exactly (176/178 development queries; historical M3.3 65/108 exact, recall 71.11%, correct empty 58.33%, still a failed acceptance gate). No real account or data was used. This native run does not include subsequent Planner/UI changes; those require a new native run.
