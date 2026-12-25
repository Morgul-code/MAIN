# Planning visibility and overnight events

The daily dialogue previously gave only a time for events overlapping a
day from the preceding evening, so an overnight block could be read as
an event beginning later today. Week headers stated only the number of
days, not the selected dates. The evening summary omitted unfinished
blocks beginning yesterday and ending today. For large plans, the text
silently capped blocks at 35, notices at 10, and evening lists at 10.

The agenda now identifies the actual selected date/range in Moscow time,
shows both dates for overnight blocks, and states exactly when a list is
partial with a pointer to the full native Plan or Tasks section.
The evening summary includes unfinished blocks intersecting that day,
even if they started before midnight. The Plan view also shows both dates
for overnight blocks. No new actions, write privileges, schedule changes
or automatic confirmations have been introduced.

## Verification

Run the portable synthetic regression on Swift 6.4.2:

```sh
python3 scripts/dot_portable_planner.py --compare-ref 264dd3d3ff00d486da3ca8c897b4444b32fe63de
```

With a sandboxed outer Linux worker, the existing `--disable-sandbox`
option permits nested SwiftPM execution. The adapter runs actual Planner,
Schedule.validate and the native test assertions using synthetic records,
not signed state or platform UI. Candidate passed all assertions.
Predecessor failed eight assertions of the same test (date heading and
interval, seven-day dates, overnight evening status, truncated blocks,
notices and evening lists). The fixture uses 40 valid fixed events and
11 tasks without durations; no private data.

Swift frontend parse passed for the Plan view. Native SwiftUI compilation,
signed persistence and the full native regression are still pending for
this candidate. This is separate from semantic-retrieval acceptance.

## Native verification (25 December)

[Run 51698306155](https://github.com/Morgul-code/MAIN/actions/runs/51698306155), job 159813291519, tested `155dd309f2fd729a229f90365eb1fe086c09642e`. 195 tests in 40 suites passed, including `agendaDatesAndTruncatedListsAreExplicit`. Release bundle, local signature verification and two-process restart passed. The pinned real native model reproduced the previous metrics exactly (176/178 development queries; historical M3.3 65/108 exact, recall 71.11%, correct empty 58.33%, acceptance FAILED). This verifies the native planning visibility changes; it does not cover subsequent read-only calculation fixes in `da08c285`. No real data or accounts were used.
