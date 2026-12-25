# Experimental goals review

Existing goal records and task links are reused; no schema or persistence
change. Plan → Цели disclosure and /цели show confirmed local goal records,
the number of exact-current-revision linked steps completed, overdue and
not yet scheduled, plus unresolved prerequisites. An accessible next step
is suggested only by saved dependency ordering, not assumed available
time, and nothing is automatically scheduled or completed. No percent
of goal attainment, no invented milestones.

Owner, unique identities, active non-disputed/non-outdated record,
authorization, queued rows, category restrictions, shield/device-only,
offline device-only, source revision, same category/sensitivity and verified
current prerequisite completion are checked. Stale revision links are
counted separately without displaying old task titles. An expired review
or disabled local context makes associated steps unavailable; the current
goal can still be inspected explicitly. Derived goal records are excluded
rather than trusting a possibly invalid dependency. A restricted task grant
does not reveal task details. Source navigation revalidates the visible
current ID/revision before opening. Nothing is sent to a model.

125 portable Swift tests / 19 suites passed, including three new goal
tests: confirmed completion, stale link, unresolved prerequisite, scope
owner/duplicates/grants/queue/offline/shield, expired or context-disabled
goal. Extended the existing signed app smoke with /цели empty fixture
and offline route checks (native execution pending). No real user data.

Native predecessor 6d1765f, run 51863420388: 319 tests / 62 suites,
signed build and two-process restart, seven live recovery tests,
178/178 known retrieval regression questions, 12/12 review-format smoke.
Frozen historical 79/90 recall, reported overall 95.18%, 34/36
correct empty; M3.3 is not formally accepted. The owner deferred
independent test day. See DOT_FEATURE_TEST_DAY.md.
