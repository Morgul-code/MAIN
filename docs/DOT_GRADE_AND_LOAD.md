# Experimental study and planning tools

Owner-authorized feature expansion while formal M3.3 acceptance is deferred.
No changes to retrieval, frozen test labels, approval policy, or persistence.

## Учёба → предмет → Прогноз и необходимый балл

The saved formula and its existing rounding are reused. The owner may enter
an optional target or use the saved threshold, and optional temporary
hypothetical marks for the unknown components. No official marks,
threshold, history, task, or source are changed. Reset on changing the
course/record, and explicit reset within the panel.

Displays the attainable range with the remaining scores between zero and
the scale maximum, remaining weight, and the lowest mark on the 0.01 grid
that reaches the target under the stored rounding rule if all remaining
components receive that same mark. A single remaining component is exact
for that grid; for multiple components it is a sufficient equal-mark
scenario, not an individual minimum. Missing weights, weights not summing
to 100%, unknown rounding, or invalid scenario are reported, not guessed.
The target can be guaranteed within the formula, reachable, or impossible
under current inputs. This is a calculation, not official grade advice.
Special course minimums, caps, retakes, bonus points, or nonlinear grading
rules not represented in the existing weighted formula are not modeled.

Example (synthetic): score 7 at weight 40%, exam 60%, nearest-integer
rounding, target 8: the exam mark needed is 7.84, because 7.83 produces
7.498 and 7.84 yields 7.504. With floor rounding the mark needed is 8.67.
Exact Decimal arithmetic uses the same rounding helper as Course.result.

## План → Загрузка плана

Shows daily coverage of the planned day by visible saved agenda blocks and
additional proposed blocks. Both travel directions and one trailing spacing
buffer per block are included; intervals are clamped to the day window
and overlaps merged. Proposed contribution excludes already covered minutes.
No unaccounted portion is claimed to be a genuinely bookable/free interval:
omitted tasks, completed return trips, conflicts, and other commitments may
not be visible. No mutations or external requests.

## Verification

117 tests / 17 suites passed on portable Swift 6.4.2 (5 new grade tests,
3 load tests, existing 109 passed). Grade tests include 320 independently
computed integer-grid comparisons across four rounding modes, plus
fractional targets, 100-point scale, missing weights and invalid assumptions,
non-mutation and rounding boundaries. Load tests include 25 independent
minute-grid comparisons plus overlaps, midnight splitting and travel/buffer
clipping. Swift source syntax parsing and staged privacy/diff checks passed.
Native SwiftUI execution and actual interaction are not yet verified.
