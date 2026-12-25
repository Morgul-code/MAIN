# Explicit source-linked card lookup without inference

Type `/сверить #номер`, `/сверить точное название` or
`Сверь запись #номер` in the main chat. MAIN displays the current saved
card (recorded value, confidence, source, version and supported structured
fields) as a local read-only reply, with the exact source button. A course
grade is calculated from stored explicit weights/rounding; missing values
are not invented. A vacancy's stage is labeled as recorded, not independently
verified. Times are actual saved start/end, never a new calendar booking.

Exact matching only, including refusal if the name/reference collides
among visible records rather than selecting whichever happens to be
authorized. Unavailable, pending, expired, disputed, outdated, done or
permission-blocked records are not treated as fresh evidence. The ordinary
record rule still denies offline data; device-only records may remain
available under the existing local permissions. Cloud mode retains existing
account-specific consent/session restrictions; no data is sent to the
cloud for this command. Switch to local mode or inspect manually if needed.
All successful links use the same volatile workspace/version capability
and are rechecked on open. No model, sync, write, operation receipt
or saved dialogue history. Direct calls into Dialogue also refuse the
explicit command instead of forwarding it.

The deterministic route is a bounded useful fallback for known structured
cards, not a solution to free-form natural-language retrieval. No
historical labels or quality thresholds changed.

## Verification

Signed Linux Swift 6.4.2 portable diagnostic: 28/28 tests in seven suites;
100 existing queries still 86/86 correct records, 20/20 empty. New cases
verify exact title/reference, confirmed arithmetic, partial title refusal,
duplicate names, missing permission, expiry, demo/cloud restriction and
duplicate IDs. Actual native workspace test verifies receipt/journal
unchanged, source revocation and no saved chat history or generator;
signed restart smoke invokes the exact chat command with no loaded model.
Native verification pending.

## First native attempt

[Run 51709703811](https://github.com/Morgul-code/MAIN/actions/runs/51709703811),
commit e98491f80531393751e6dbb7a3496a3421ded0aa:
208 tests, one fixture error. Actual workspace test passed; bundled
application built/signed, and two-process restart printed "PASS exact saved
card in actual chat · no generator" and "PASS local source navigation".
A native test attempted to create two identical active fact records;
the real policy correctly rejects that duplicate. Portable fixtures did
not exercise that persistence restriction. Change only the second
fixture's kind (preference) to create a legitimate same-title collision
between different record kinds. The same collision and permission assertions
remain. Native hybrid evaluation was skipped because of the fixture error.
A new native run is required before marking the whole suite green.

## Successful native retry

Run [51713193732](https://github.com/Morgul-code/MAIN/actions/runs/51713193732)
at 95c4ccd4c981854cd1c59d7414bf24b9cbc720bf: 212 tests in 49 suites passed,
including DotExactMemoryTests and DotExactWorkspaceTests. Signed release and
two-process create/verify passed; actual smoke log confirmed exact saved card
in actual chat with no generator. Historical M3.3 hybrid metrics unchanged.
