# Direct task checkbox (local workspace)

The explicit task checkbox and «Завершить» in the priority view are owner
actions, not generic mutation commands. A click commits exactly the displayed
record/revision, toggling completion and dropping any existing cloud audience as
the previous manual edit did. A completed row may be explicitly reopened. No
review sheet is published and no detail is selected. If the owner already has
that exact detail open, only that detail refreshes. The list, search and selected
scope stay mounted; normal row removal may move the viewport at the boundary of
a shorter list, but there is no programmatic scrolling or reset.

The local workspace still runs the existing queue/dependency checks, signed
policy review, apply, protected persistence and bound receipt pipeline. The
ordinary local database uses the existing local IPC, not an external service.
An offline Mac-only record persists directly; non-device data requires
connection to the local database. A lost IPC result remains queued/unconfirmed
rather than successful. Remote workspaces and disconnected ordinary database records keep the previous
explicit review flow (button help uses an ellipsis); they can never enter the
direct path. Stale/changed records, blocked dependencies, invalid grants, active
approvals, blocked contexts and locked or busy clients are denied. A task whose update would invalidate a derived record
is not eligible for the direct path. Existing chat and model actions continue
through their unchanged approval interfaces.

No change to the Todoist account or other integrations. Imported local copies
remain local; their completion is not an external write. No change to memory,
keychain, provider calls, or the authority of generic edit/delete operations.

Synthetic App tests: exact clicked row, single receipt, persistence across
restart, completed/reopened, unrelated rows untouched, search/scope/filters
preserved, no sheet or detail selection, stale/repeated click, revoked and
blocked write, busy, pending review, remote and wrong workspace, replica
conflict, dependency. Native signed-app smoke:
`MAIN.app/Contents/MacOS/MAIN --ux-audit --direct-task` verifies both a
device-only task and ordinary local IPC task, with before/after and completed/
reopened screenshots. Runs with disposable synthetic encrypted storage.
