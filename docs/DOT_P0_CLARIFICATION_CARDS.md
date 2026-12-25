# Local source cards for contradictory or ambiguous memory

Before: the memory verifier could correctly decline an ambiguous question,
but the user received a generic clarification without the competing saved
records. It was difficult to find and correct the relevant facts.

Now conflict and ambiguity replies show at most four permitted candidate
cards with bounded (120-character) previews, confidence, recorded source
and revision, and the existing exact read-only source button. They are
clearly records to inspect, not established answers. If additional candidates
exist, the reply explicitly says the list is truncated. Ordinary successful
retrieval keeps the previous behavior (no candidate preview). An overloaded
multi-clause question still asks the owner to split it; no partial pack.

Clarifications keep an empty model payload and empty evidence ID list.
The UI branch is a local reply, no generator or operation receipt, and
does not enter saved conversation history. The candidate sources are
bound to the same volatile workspace scope/version/session as existing
links, and the final freshness check now covers both actual evidence IDs
and local clarification source IDs. Opening a candidate rechecks source
permissions and live generation; never automatically edits or selects
one contradiction. Sensitive, expired, pending, blocked and revoked rows
remain governed by existing scope restrictions. Re-authorizing a record
does not revive a stale link.

Signed Linux Swift 6.4.2 portable diagnostic: 33/33 tests in nine suites;
100 existing queries unchanged, 86/86 correct records, 20/20 empty.
New tests cover bounded conflict previews, hidden local/other cloud scope,
empty payload, the ambiguity route and no previews on normal answers.
Actual native workspace tests exercise local and synthetic cloud modes,
source revocation/session change, no provider call, state mutation or
saved chat. Swift syntax parsed; full native verification pending.

This is a user-controlled clarification path, not an improvement claim
for automatic historical retrieval. No acceptance label/threshold changed.

First native [run 51717346387](https://github.com/Morgul-code/MAIN/actions/runs/51717346387) was cancelled by the runner pool before any Mac was allocated; no test result. Superseded by next candidate including the reviewer harness; no overlapping runner request.

## Native confirmation

[Run 51719673396](https://github.com/Morgul-code/MAIN/actions/runs/51719673396), commit da69c7153bead31fceeb65f3bd9b829c59d9cc9f: 216 tests in 51 suites PASS, DotClarificationCardsTests and DotClarificationWorkspaceTests PASS, signed build and two-process restart PASS. Historical and development corpus metrics unchanged; no claim of historical acceptance.
