# Experimental career and grappling dashboards

Owner-authorized functionality expansion while M3.3 acceptance is deferred.
No changes to retrieval, frozen labels, actual accounts, model APIs or
external services.

## Карьера / Сводка / /карьера

Saved stage distribution (not conversion analytics); active, overdue,
upcoming seven calendar days, missing deadlines, no recent manual source
check (older than 14 calendar days or absent). Closed/offer positions are
counted in stages but not treated as active. Active positions are ordered
by overdue, interview, next deadline, priority, then stable tie break.
The saved stack is a checklist: exact case-normalized distinct terms
are matched only to currently permitted, explicitly verified, locally
allowed career skill facts of the same sensitivity, not guesses about
synonyms or expertise. Missing verified record means "to check", never
that the person lacks a skill. No sending, external lookup, or change.

## Борьба / Сводка / /тренировки

Seven Moscow calendar days including today, the preceding non-overlapping
seven days, and thirty calendar days including today. Counts, sum of
explicit durations, sample counts for known duration/load/recovery,
arithmetic means (one decimal) of recorded subjective load/recovery,
per-day count for seven days, and up to ten recent entries in the app.
Future observations excluded; unknown values are never zero-filled.
A lack of recorded activity doesn't prove no training. The summary
does not diagnose health, prescribe a workout, or infer skill gains.

## Scope

All inputs are current permitted snapshot rows, with owner/duplicate
identity check, blocked context, queued rows, withdrawn/missing linked
dependencies, invalid or inactive/review-expired records excluded by
UsableEvidence; explicit memory grant required. Offline only device
rows; shield device-only. Future observation excluded. A blocked or
unavailable category displays unavailable, not a misleading zero.
Row navigation revalidates exact record revision; summaries never alter
records. Local commands use the same summaries, bounded text and
Dialogue local replies; direct provider path reserved. No private data
sent, no inference or new grants.

## Verification

122 portable Swift tests / 18 suites passed, including five new module
tests (stage/deadline boundaries, verified skills, queue/revocation/
identity scope, calendar windows, missing values, local command output).
Native-only route guard test added. Swift source parse, staged privacy
and diff checks passed; actual native UI/build remains needed.
