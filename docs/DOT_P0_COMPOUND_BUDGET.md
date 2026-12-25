# Compound memory questions: explicit evidence budget

A question split into more than four recognized clauses previously lost
everything after clause four. Even with four clauses, an answer involving
a name binding may need two records, forcing one entire clause out of the
limited context. The packer maximized coverage but the caller never learned
the answer was incomplete. A local generator could claim a complete answer
from the partial payload.

Keep the existing four-record limit and ranking strategy. Count detected
clauses before truncation and the distinct required records in all supported
groups. If at least one group is relevant but the clause or required-record
budget is exceeded, return a local clarification asking the owner to split
the query. No evidence IDs, excerpts, source links or model payload are
returned. Unrelated multi-clause questions with no evidence still produce
an empty context. A smaller query that fits retains its original ranking.
This change does not pretend to identify every natural-language clause
or prove that a relevant record exists for every part.

Signed Linux Swift 6.4.2 portable diagnostic compared the original ranker
at f1c24bc6b6fe04c305ce3b38588d64e7fc648829 with the same new tests:
four failed assertions in two tests (fifth clause and alias budget);
candidate passed all 26 tests in six suites. All 100 previous lexical
regressions continued to return 86/86 correct records and 20/20 empty.
The additional native Dialogue test checks the actual send path with
a stubbed ready local provider: clarification is a trusted local reply,
not a new operation receipt, and no generation request is sent.
Native execution and historical hybrid corpus are still pending.

No thresholds or historical labels changed. The closed M3.3 gate is
unchanged; no real accounts, data or services used.

## Native confirmation

[Run 51706121088](https://github.com/Morgul-code/MAIN/actions/runs/51706121088),
commit 00fb7d7d21bf506918efbd5d47ace4174d0116d8: 205 tests in 45 suites, both
DotCompoundBudgetTests and DotCompoundDialogueTests passed; signed bundle
and synthetic two-process restart passed. Historical M3.3 remained
65/108 exact, 64/90 recall, 64/72 positive precision, 64/87 overall precision,
21/36 correct empty. Open development corpora remained 176/178 exact,
143/145 recall, 68/68 empty, zero false rows. No acceptance claim.
