# Foreground processing of already authorized source caches

No provider requests are initiated by this feature. Gmail and Calendar panels
already show transient manually fetched caches; Todoist destroys its lease at
load start. A transient credential **digest** from the explicitly initiated
Todoist read identifies that transition without storing a token or reading
Keychain from observation. It is cleared on cancellation, completion, or
selection invalidation. Only a fresh successful lease permits projection.

Each visible source panel needs the existing exact account read grant, the
existing observation grant, and a separate explicit button for one volatile
session. The existing cache is not auto-processed on activation; a strictly
newer successfully fetched snapshot is eligible. Attempts limited to 12 in
30 minutes, at least 15 seconds apart; skipped snapshots are not replayed.
No background polling, model calls, retry queue, or automatic remote writes.
App inactive, collapse, disappearance, grant/account/profile change, failed
snapshot, cancellation or error stop the session. No persisted auto permission.
Deadline uses monotonic uptime, not device clock adjustments; freshness uses
the existing checked snapshot date and five-minute limit.

Admission binds exact profile, generation, account digest and observation
grant UUID. The Workspace refresh checks that expected grant epoch before
projecting, then its existing CAS verifies journal grant and encrypted profile
revision at mutation. Revocation/regrant cannot revive an earlier session.
The normal manual refresh retains its existing default behavior.

This deliberately does not enable continuous remote polling, background
credentials, or observation of emails/message text, personal finance or raw
service identifiers. Tests exercise pure admission and a synthetic Workspace
revocation/regrant, without real accounts or network.
