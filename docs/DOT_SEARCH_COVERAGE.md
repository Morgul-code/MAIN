# Per-answer memory search coverage (25 December 2026)

Previously the diagnostic flag `usedVectors` could be true with only one
indexed record. The UI showed sources but gave no indication that some
records had only been searched by words, or that semantic search was
unavailable for that question. A retrieval method is not an answer-quality
guarantee; the interface must not imply that it is.

## Change

Record one immutable, optional search-coverage value on the selected
PersonalContext and corresponding Exchange. It is calculated after the
request freshness check, using actual successful query embeddings and all
permitted rows (including deliberately lexical-only cloud-authorized rows).
- Hybrid: all eligible rows had validated vectors for this query.
- Partial: semantic comparison ran, but some eligible rows were lexical-only.
- Lexical: no semantic comparison ran for this query.

No notice on an unrelated empty lookup, no eligible records, direct exact
lookup, or a request that was aborted. This avoids revealing merely that
memory exists, and leaves empty-context authorization unchanged. The
indicator describes the method, not reliability or completeness of the
retrieved records. Partial/lexical indicators visibly explain that facts
could have been missed; full hybrid has a tooltip/accessibility explanation.
A selected long record offered as a local source card carries its search
method too. The snapshot is specific to its response; no later lookup can
rewrite that response's coverage.

No model prompt, archive, network transport, persistent schema, operation
receipt, or permission scope contains the new metadata. Existing context
invalidation removes exchanges with source cards. Existing audit scripts
and retrieval scores are unchanged.

## Verification to date

Signed Swift 6.4.2 Linux:
- 45/45 lexical regression tests, 86/86 correct record IDs and 20/20 empty.
- Six scripted embedding-recovery/coverage tests passed, one real-model
  test intentionally skipped (no server in this run). Complete/partial,
  query overflow with retained cache, known/unknown failure, cancellation,
  no vectorization, zero records and unrelated question covered.
- Actual production Dialogue, History and LocalProvider stream executed
  using scripted HTTP and local-only portable adapters: 3/3 tests passed.
  Generator request JSON contains the original selected evidence but no
  coverage message. Local long-record clarification never starts chat
  inference; ordinary next turns neither inherit the label nor replay
  previous personal evidence. Archive excludes personal and local turns.
  This also corrects the native test's expected contextCount: local
  clarification counts displayed source cards (one), not model inputs
  (zero); the HTTP request count and empty payload prove no generator call.

Reproduce with:
```sh
python3 scripts/portable_retrieval.py
python3 scripts/dot_portable_hybrid.py --recovery-tests
python3 scripts/dot_portable_dialogue.py
```

All portable adapters are synthetic. The dialogue adapter explicitly
denies every cloud and real HTTP route and excludes candidate extraction;
it preserves the production local streaming and archive logic. The native
cloud-authorization/coverage tests and actual SwiftUI build passed in
[run 51766055451](https://github.com/Morgul-code/MAIN/actions/runs/51766055451).
Visual operation on the owner's physical device remains unverified.

The old candidate 71dabf8's real pinned model rerun already passed 6/6
(5.346 s) on Linux with long-document lexical recovery and a local source
card, but the added coverage assertion has not been run with real vectors
on this new candidate. Native CI remains the next validation. This is not
a change to frozen scoring, historical gate, or permission for real data.
