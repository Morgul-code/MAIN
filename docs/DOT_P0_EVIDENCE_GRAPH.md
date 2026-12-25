# Evidence dependency graph and pending approvals

Two defects in the previous workspace path:

1. Recursively traversing every parent for every child recomputed shared
   ancestors. A chain whose i-th row refers to both previous rows has
   Fibonacci-many paths: only 512 records can require an infeasible
   recursive walk. Deep or restored/corrupt cyclic graphs also require
   fail-closed handling. Identity ambiguity must not be hidden by choosing
   the first row with a matching ID.
2. Source opening and explicit card lookup already stop while a mutation
   awaits approval. Automatic retrieval's entry point did not enforce
   that boundary. In particular, if a deletion is waiting for confirmation,
   the old content can still be selected by a new memory search.

Replace the repeated walk with a queue of zero-prerequisite records;
each edge contributes once to a dependent's prerequisite count. If a
parent is expired, inactive, invalid, queued, blocked, disconnected,
of different sensitivity, has revoked local permission or wrong linked
revision, its dependent cannot become ready. Cycles, missing parents,
self references and descendants stay unvisited. Fail closed on mixed
owners and duplicate IDs. Keep original input ordering of allowed rows.
No expansion of consent; provider-specific authorization remains a
separate filter in PersonalContext.

Check that workspace is not busy and has no unresolved approval at
search readiness, start, async freshness check and result handoff.
A cancelled approval permits normal search again. No mutation or new
authority is introduced.

Synthetic tests include a 512-node shared-parent DAG, cycles, missing
and deleted references, conflicting identity, queue/offline/category
revocation, expiry, different sensitivity and linked revision. Native
workspace test verifies search/explicit lookup both refuse during
pending deletion and recover after cancellation.

The tests cover eligibility and resource behavior, not arbitrary
physical-system security or whole-disk + witness rollback.

## Portable verification

Signed Linux Swift 6.4.2 ran 31/31 tests in eight suites on actual pure
implementation. All 100 previous lexical cases unchanged: 86/86 correct
records and 20/20 empty. The 512-node shared-parent graph resolved in
11.24 ms on this Linux worker (one observed diagnostic, not a MacBook
performance guarantee); blocking either dependency root removed all
its descendants. Cycle, identity, scope/revision tests passed. Actual
native workspace entry point, persistence policy and full historical
hybrid recheck are pending. The initial recursion was inspected, not
run on a pathological 512-node input.
