# Experimental local weekly control centre

Owner direction, 26 December: continue functionality in the independent
branch while awaiting a later dedicated testing day. This is not a
successful M3.3 acceptance or authorization to use real personal data.

## User entry points

- Plan → 7 days: a rolling review as of today, separate from the selected
  agenda date. Completion in the last seven Moscow calendar days, open
  tasks, unplanned/missing durations, overdue and next seven calendar day
  deadlines, course risk and missing formula information, active
  vacancies/interviews, recorded grappling sessions and duration.
- /неделя, «итоги недели», «сводка недели», «покажи сводку недели»:
  same snapshot rendered directly on the Mac; no generator/model,
  externally sent text, synchronization or record mutation. No
  schedule or action is confirmed.
- Alert rows open the underlying task/course/vacancy. A course risk and
  its deadline appear together, not as duplicate alert cards. Deadline
  counts refer to saved records, not unique real-world events. No automatic
  task creation or rescheduling.

Current confirmed snapshot only. Pending changes, revoked categories,
permission-disabled record types, offline cached non-device rows,
stale linked revisions, ambiguous owner/duplicate identity and invalid
records are excluded; their names are not disclosed. Confidential mode
includes device-only records. The review does not promise full coverage.
Completion uses the most recent unfinished→completed history transition,
not last-edited timestamp. Training statistics are logged durations only,
not estimated exercise or medical advice.

The new UI and direct Client path remain to be verified on actual macOS.
The Linux adapter executes real domain/WeekReview source and synthetic
fixtures, not SwiftUI or the macOS Keychain. No source, frozen corpus,
retrieval threshold, or prior score is changed.

## Historical label audit handoff (private reports retained separately)

On 26 December, the owner supplied two independent model reviews
(GPT-6.2 and DeepSeek). Both contain all 108 indices; every quoted
source span matches the original facts. The original source SHA256
4fab38fbd3e1baad0663f55d30273f87737e16b49dbea51c2f686efa9ddcbe4b
and the unlabeled copy SHA256
13d1ed4017b67b619282f13286eb3046bf38eab258000eebee5c2f38a6cb879b
were independently recomputed. Unlabeled facts and questions exactly
match the original arrays. GPT-6.2 disagrees with 37 original questions
(36 old reference removals, five added). The two reviewers agree on 83
of 108 supported-reference sets when ambiguous references are omitted;
both withhold support for 18 original reference pairs and both add
three, including eight of the eleven currently missed old reference
pairs. DeepSeek sometimes considered a partially proven premise
supported; GPT-6.2 often declined it. These are diagnostic agreements,
not adjudicated replacement labels. Actual original frozen retrieval
remains 79/90 portable, 77/90 last completed native; no re-scoring to
claim a pass.

Testing day: adjudicate direct versus partial versus unsupported
evidence and unresolved add/remove disputes separately; preserve both
original and any explicitly owner-approved additional protocol.
Freeze the candidate and run a genuinely unseen separately checked
synthetic native corpus without exposing its labels to retrieval. Run
known regressions, actual local signed app, restart, new weekly UI and
read-only command, offline/permissions. No personal data, actual
external services, main merge or release authorization follows from
this experimental expansion.

Portable execution: 107 tests, 14 suites, no failures, including five
new review tests. Swift syntax parsing of modified app/core files passed;
this is not native SwiftUI compilation. Privacy and staged diff checks
passed. Actual native route guard test is included for later verification.
