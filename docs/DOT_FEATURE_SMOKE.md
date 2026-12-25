# Functional integration probe

The existing signed-bundle two-process restart check uses a disposable
synthetic Keychain service and workspace. Its verification phase now
calls FeatureSmoke through the actual Client.submit entry point:

- /неделя, /карьера, /тренировки with a connected synthetic fixture:
  check expected counts and source facts, local-only reply, no generator,
  no approval, no queue, no replica revision/journal or grants change.
- Apply category denial to the synthetic workspace and verify all three
  commands with blocked career/sport; restore the original grants; check
  shield with non-device records masked. No permanent scope change.
- Disconnect and verify each summary no longer displays cached non-device
  records.
- Compute the exact grade forecast using a temporary copy of a saved
  course, check agenda load from actual Planner.plan, exercise start,
  pause, resume, reset with an injected ContinuousClock instant; leave a
  timer active in the create process and verify fresh process idle.
  Saved task, course, cursor and journal unchanged.

Diagnostic output is fixed marker/command names, not record dumps.
No real profile, external account, actual provider request, spend, or
UI/window automation. This is a real app route and process lifecycle
probe when executed by scripts/check_restart.sh on macOS, not a visual
click-through. Existing signed app and retrieval acceptance are separate.

Portable verification after this source-only integration change:
122/122 tests, 18 suites passed, signed Swift 6.4.2 syntax parsing of
changed app files passed, staged privacy/diff checks passed. The new
FeatureSmoke itself needs a native build and execution before claiming
these integration checks passed.

Last completed native at 237755e, GitHub run 51860218418: 313 tests / 60
suites (26.069s), 7 live-model recovery tests, signed app and existing
restart checks success. Historical frozen recall 79/90, positive precision
97.53%, reported overall precision 95.18%, correct empty 34/36, 94/108 exact,
development sets 178/178 exact, opened reviewer smoke12/12. Historical
gate still not passed; independent fresh test and adjudication deferred
by owner. Note portable previous overall 79/82 (96.34%), correct empty35/36; do
not combine or silently change results.
