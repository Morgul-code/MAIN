# Experimental focus mode

In the Plan view start a generic timer (5–180 minutes) or click «Фокус»
on an eligible task's block (1–180 minutes). Pause, resume, confirm reset,
or dismiss a completed countdown. The compact strip persists when the
Plan sheet closes; it shows only countdown and controls, never a title.

The countdown is process-local and uses Swift ContinuousClock instead of
the wall clock. It counts elapsed time including OS sleep; completion
does not prove productive work. A timer does not save a record, mark a
task done, reserve a slot, change a due date, call a model, access a
microphone, ask for system notification permissions or send anything.
Closing MAIN resets it. No promised background notification or activity
tracking. A second start is refused until the current timer is dismissed
or reset. Task association is an ID and revision only; visible title is
read afresh from currently permitted rows, device-only in shield mode.
A stale or unavailable task leaves the generic timer usable.

Portable Swift: 109 tests / 15 suites passed, including timer boundaries,
pause/resume, elapsed time clamp, explicit start restrictions and reset.
Swift syntax parsing of modified app files passed; macOS SwiftUI build,
interactive focus UI, sleep/wake, and restart still need native checks.
Existing frozen retrieval acceptance status is unchanged.
