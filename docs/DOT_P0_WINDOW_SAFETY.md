# Read-only time-window safety (25 December 2026)

## Reproduced defects

The conversational window estimate used a different set of occupied periods
than the actual schedule validator. An already completed event could still
require its return journey and buffer, but it was omitted from the estimate.
The estimate could therefore suggest 09:00–09:30 even when the exact same
booking was rejected by the schedule validator. Conversely, an unfinished
flexible block whose end was already in the past counted against the daily
limit in the estimate, despite not counting at execution time.

The first recognized day was silently applied to subsequent time expressions,
even if the question also named another day. Durations expressed as bounds
(e.g. "не менее 30 минут", "до 30 минут") could be presented as exact times.
And conjunctive lists could silently omit the second explicitly timed task.

## Changes

- Reuse Schedule.returning and the same active-flexible count as the real
  validator; no extra authority or changes to stored schedule.
- Refuse ambiguous mixed-day, alternate-time, approximate-time and bounded
  arithmetic rather than inventing an exact calculation.
- Recognize a simple "и" between two clearly timed activities. Count the
  stated duration/deadline expressions separately; when the parser cannot
  account for all of them, ask for a complete list instead of emitting a
  partial calculation as a complete one.

## Verification

Run the actual pure implementation on signed Linux Swift 6.4.2:
```sh
python3 scripts/dot_portable_window.py --compare-ref 155dd309f2fd729a229f90365eb1fe086c09642e
```

With a sandboxed outer Linux worker, the existing `--disable-sandbox` option
permits nested SwiftPM execution. Predecessor failed eight assertions in two
tests; candidate passed both groups. The fixture uses actual Schedule.validate
for occupied-window rechecks; the test also verifies that the new proposed
window passes validation while a collision is rejected.

A separate deterministic earliest-start oracle enumerated all allowed
five-minute windows for 250 synthetic scenarios with varied day boundaries,
travel, break, earliest start, deadline and five occupied intervals (including
overlapping intervals). Real Planner.place agreed in all 250 scenarios;
every actual placement also passed independent overlap and fit checks.
No changes to Planner.place were required.

The native tests include the full Conversation.interpret entry point in
addition to the read-only calculator and oracle. Their native execution,
SwiftUI and signed state are not proved by the portable test. No real
profile, provider, paid service or main-branch change was used.

## Native confirmation

[Run 51701858292](https://github.com/Morgul-code/MAIN/actions/runs/51701858292),
commit b4587cc067a57497ca8132277aa36b89d60211b1, passed 199 tests in 42 suites.
Both DotWindowSafetyTests and DotPlannerOracleTests (250 scenarios) passed.
The signed release build and synthetic two-process create/verify also passed.
The real isolated retrieval results were unchanged: historical 65/108 exact,
64/90 recall, 64/72 positive precision, 64/87 overall precision, 21/36
correct empty. The three opened development sets gave 176/178 exact,
143/145 recall, zero false rows, 68/68 correct empty. **Historical M3.3
acceptance remains failed.** CI success is not a release authorization.
