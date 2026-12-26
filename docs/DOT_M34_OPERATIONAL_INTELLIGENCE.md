# M3.4 — Operational intelligence

The owner identified a concrete architectural gap: a conversational model
knew the MAIN persona, but did not have an interface to its local actions.
This preview introduces one bounded action interpreter for the three model
routes, while retaining the existing trusted local execution mechanism.

## Flow

1. Explicit local commands, read-only module queries and existing
   deterministic scheduling/follow-ups run on the Mac.
2. An explicit but noncanonical action request may use the selected ready
   provider in a single interpretation request. The provider receives only
   the current deliberate input and the action schema. No workspace records,
   retrieved memory, chat history, permissions, credential text, IDs or
   earlier action results are provided. Gemini uses the documented JSON
   response schema with the existing Free-tier session permission; ChatGPT
   uses its existing included-usage route; local Ollama uses the schema.
3. Allowed suggestions: create a task, complete a task, change a due date,
   rename a task, propose an exact first-person memory. The model selects
   literal spans for one action only. Ambiguity, mismatched action, invalid
   JSON or omitted/fabricated parameters cannot create an operation. Exact
   target/revision resolution, scope, schedule and policy checks are local.
4. The existing operation review shows the proposed change; only confirmation
   applies it. A disconnected server produces an explicitly pending receipt,
   not a claimed commit. No deletion, external mail/calendar writes, shell,
   arbitrary tool execution or model-reported success.

A normal conversation now honestly identifies the MAIN application and the
separate action channel. It may not claim execution.

## Local memory independent of provider

- `/поиск <слова>`, `/сверить <название или #номер>` and the explicit
  `Что ты помнишь о …?` request use a Mac-only read path in Local, Gemini
  and ChatGPT modes, even without a ready chat provider. Results are saved
  cards, exact quotations or explicitly labeled candidate matches, not
  fabricated answers. No provider request, and the local reply is excluded
  from provider context and the ordinary replayable archive.
- Sources bind to the current workspace, revision and grant generation.
  The intentional local-display channel can be opened from any non-demo
  conversation; regular cloud-inference sources retain their original
  destination and audience restrictions. The shield filters device records.
- The operational command view no longer uses every raw replica row. It
  excludes queued, revoked, stale, unavailable and unauthorized records;
  valid completed tasks can still be reopened.

## Day overview

`/день`, «Сводка дня», «Что сейчас в приоритете» shows confirmed due
tasks, current/next booked block, missing durations, education risk,
interview preparation and latest logged training in one local response.
Dates are Moscow time. The overview does not create appointments, send
notifications, independently verify third-party services, or diagnose
recovery. M4.3 can reuse it without duplicating domain calculations.

## Acceptance and known limits

The unit tests cover literal argument validation, wrong tool/target/date,
scope, multiple actions, provider request shape, revoked source access
and the combined day report. Client tests exercise local read → one typed
request → operation review → real queue outcome → ordinary conversation
with no replay of the saved records. Portable Linux tests compile actual
routing, command and evidence code; native CI is separately required.

This is a bounded first version of application tools, not an unrestricted
agent or native provider function execution. The caller must state the
requested action; unsupported/missing fields require clarification.
It deliberately does not send local memory to Free-tier Gemini or auto-run
a tool from an unsolicited model response. No paid calls or real accounts
were used in testing. Real provider behavior and interactive Mac use remain
to be checked on synthetic inputs. M3.3 independent memory acceptance and
full M4 remain open.


## Final QA pass before M4 integration

The first native run of M3.4 built and passed 362 tests in 77 suites,
but the signed restart probe identified one changed empty-memory reply.
The exact established no-evidence response is restored; neither missing
memory nor a disconnected replica implies that a remembered fact exists.
Added the signed app's synthetic interpreter → review → actual local
server commit → exact task completion → verified receipt smoke path.

The action classifier also recognizes polite/infinitive requests without
interpreting questions about how to use MAIN as execution requests.
Duplicate JSON keys, partial numeric arguments and ambiguous spoken clocks
are rejected rather than silently dropping dates or confusing a start time
with task duration. An explicit personal memory command from Gemini/GPT
can use its exact clause on-device without a cloud interpretation call.
Local operations exclude dependency parents denied by current grants.

No real provider, user profile or paid service was used in this QA pass.
