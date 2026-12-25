# Explicit local memory candidate browser

New separate UI path: type `/поиск слова` in local MAIN dialogue. This
is not an asserted answer, nor a request to the model. The program
returns up to four live authorized cards containing **all** meaningful requested
lexical terms in the actual record text (not topic metadata), with a
bounded preview and existing exact source navigation. Exact phrase match
is ordered first; then shorter text and stable record ID. A local no-match
message is explicitly not proof of absent information. `/сверить #номер`
still opens the exact current source. Use either while the model is
unavailable; cannot run in demonstration or cloud mode. No new grants,
model dependency, actions, provider payload, network sync, or dialogue
archive/replay; the existing workspace scope, generation, owner, approval,
revocation, expiry and sensitivity protections apply.

This path is also isolated from the sparkle/propose button and direct
`CandidateReader.propose` calls. Explicit status, exact lookup, candidate
browse and explicit recall are read-only and cannot enter automatic
proposal extraction. The UI hides the proposal shortcut for these
commands and displays a local browse hint. Source button terminology
now describes an available record for inspection, not proof of its truth.
This closes a direct proposal-button route that could otherwise have
sent a local read-only command to a model if invoked outside normal
submit routing.

This does **not** broaden M3.3 answer admission, change the existing
historical labels or claim better recall. It gives the user a productive
safe alternative when evidence is uncertain or the local model is
unavailable. The experimental QA candidate model stays outside this
route. Final portable 71 tests in 13 suites passed (two new browse cases),
legacy 100 lexical cases 86/86 rows and 20/20 empty, 160/160 matrix
unchanged. Native workspace/UI build verification remains required. The native integration test
checks local card resolution, no model request, no write, no archived
exchange, grant revocation and offline behavior, and direct proposal
rejection for the four read-only command categories.
