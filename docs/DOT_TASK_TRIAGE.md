# Experimental daily task triage

The Tasks section now opens a separate read-only «Разбор задач» overview,
with selectable counts and filters: overdue, today (future due or
unexpired booking intersecting today's Moscow day), blocked, unscheduled,
all open. /приоритеты provides the same ordered snapshot through the
local chat pathway. Overdue comes first, then today, blocked, high
priority, missing time, remaining tasks. Categories can overlap.
Expired booking alone does not count as today's actionable block.
The overview does not create, finish, reschedule or publish anything.

Only current permitted confirmed records, with exact owner, unique ID,
permissions/blocked categories, offline/device-only and shield scope,
queue and validity checks. A predecessor must be explicitly completed,
permitted, same sensitivity; missing/hidden/queued is not completion.
A related goal/course/job/training source must be permitted, exact
revision, same category/sensitivity, active and current; closed vacancy
or expired review is flagged. No hidden source details are displayed.
Task details open only after revalidating current visible ID/revision.
A missing time or unresolved source is not inferred as available capacity.

128/128 portable Swift tests in 20 suites passed, including three new
triage tests (day boundaries, exact dependencies/related source, blocked
grant, queue, shield, offline and owner/duplicates). Swift parse and
staged privacy/diff checks passed. The signed-app synthetic restart probe
also now includes /приоритеты connected and offline tests; native
execution required before claiming that route tested in the app.

Latest completed native predecessor b2a20b8, run 51866761282: 319 tests
in 62 suites, signed build, all four integration markers for actual local
commands, calculations/timer, category denial/shield, offline, seven live
recovery tests; 178/178 known retrieval regression cases. M3.3 historical
79/90, reported overall95.18%,34/36 correct empty, not independent
acceptance. Goal candidate 71f1c8b and this triage candidate must receive
their own native confirmation. No account data or paid service used.
