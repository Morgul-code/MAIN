# Verified source navigation

The chat already showed local provenance labels, but they were not actionable.
The owner could see a record reference and version without being able to open
the exact source directly. Copying a short ID into search can be ambiguous.

Each genuine retrieval source now carries internal origin metadata: owner,
record ID/revision, destination and registration. The workspace binds these
sources to a fresh in-memory instance identifier, current generation and
provider session. These fields are neither part of the model payload nor of
saved chat. The new "Открыть источник" button is produced by trusted UI code,
not from any text returned by a model.

Opening a source resolves its full ID against the workspace's usable records,
rechecks owner, instance, generation, version, mode, cloud registration/session,
current authorization, expiry, blocked categories and pending/derived state.
No fetch, inference, new permission, mutation or receipt is issued. If changes,
reconnection, expiry or revocation render a source stale, the UI refuses and
points to the owner-controlled memory section rather than selecting a different
record with the same short ID. Selecting a valid source opens its details, not
an edit or approval; any later user editing still goes through existing policy.

## Evidence

Signed Linux Swift 6.4.2 isolated portable test: 23/23 tests passed, including
the new source-resolution group (wrong workspace/generation, owner, mode,
registration and session; missing/duplicate/deleted/revoked/expired records;
revision change; exact smoke query). Existing lexical diagnostics remain
86/86 relevant records and 20/20 empty, with no change to any retrieval ranking
or frozen label. The extra source metadata is absent from the model payload.
App and workspace Swift sources passed frontend syntax parsing.

Native integration tests verify exact source, no operation, block during
approval, cancellation, edit, revocation/repermission, disconnect and new
workspace. The signed two-process smoke now additionally invokes the actual
client source-opening entry point against a synthetic record, checks correct
panel selection and unchanged cursor/journal/queue, then verifies refusal
after disconnection. Native runtime and UI compilation are pending; portable
evidence does not establish these results.

This improvement makes evidence inspection more practical; it does not
resolve historical retrieval acceptance or authorize personal data.

## First native attempt

[Run 51705434420](https://github.com/Morgul-code/MAIN/actions/runs/51705434420),
commit f1c24bc6b6fe04c305ce3b38588d64e7fc648829, did not build. The separate
MainApp target's smoke test could not read the MainCore PersonalContext
sources property because its getter had internal visibility. The source
metadata remains fileprivate; expose only the existing read-only package
getter (setter stays private). This is not a new provider payload, permission,
or public API. The next native run must still verify the actual workspace
test, bundle signature and process-level source navigation before marking
this work complete.

## Successful native retry

Run [51706121088](https://github.com/Morgul-code/MAIN/actions/runs/51706121088),
commit 00fb7d7d21bf506918efbd5d47ace4174d0116d8, passed 205 tests in 45
suites, including both DotSourceNavigationTests. Signed release and
two-process create/verify passed. Actual smoke log: "PASS local source
navigation · matching live version only, no write, no model". The original
historical retrieval quality gate is still failed (same four corpus metrics).
