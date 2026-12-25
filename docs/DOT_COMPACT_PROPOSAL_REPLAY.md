# Proposal replay and answerability corrections

This is an **opened synthetic diagnostic**, not independent acceptance.
The actual model's suggestions were frozen in
[DOT_COMPACT_VERIFIER_RESULT.json](DOT_COMPACT_VERIFIER_RESULT.json).
The portable Swift diagnostic runs the repository's actual ranking and
evidence code. It uses local authorized scope and the existing query-level
owner/assistant guard. The scorer sees the labels separately; Swift sees
only question text, synthetic records and proposed IDs. No additional
model call, external service, production injection, or model permissions.

## Why model suggestions cannot be treated as proof

The initial replay on 3da99c8 selected from Qwen's proposed rows only;
the normal ranker removed both incorrect proposed records but retained
12 of 17 required rows. A conservative variant required a typed relation,
nonempty exact subject tokens in actual text, original requirements,
same-assertion proof, exactly one eligible direct proof across the full
authorized scope, and membership of Qwen's proposed IDs. It retained only
2/17. This means the current explicit rule vocabulary is insufficient for
arbitrary paraphrases, not that the model's other answers are necessarily
wrong. Unparsed or ambiguous suggestions should not become confirmed
evidence. The candidate-only ranker can see fewer conflicts than the full
context policy; its agreement is not a safety guarantee.

General answerability bugs found in the opened fixture and the previous
160-case matrix were fixed in the normal Swift verifier, independent of
model use:

- Named event venue needs a venue instead of a weekday, plus the same
  named event; ambiguous subordinate events and hypothetical/negated
  locations abstain. Explicit object whereabouts need the requested
  object, an actual location and no negation/other-owner substitution.
- Conversational duration questions need an actual duration predicate
  and quantity; common additional color terms are supported.
- Explicit completed-action questions require a matching past action
  by the owner; a directly asserted negative can answer yes/no, an
  intention cannot. Explicit actual use/already playing requires the
  actual action and subject, not a plan or negated use.
- Variety needs a stated variety tied to the requested plant, not just
  the word "сорт"; hourly income needs amount, occupation and owner.
- Provenance "от кого у меня" includes direct receipt/inheritance,
  purchase and gift, not merely a gift. Unknown source and another
  person's purchase do not qualify. Specific gift queries still require
  a gift relation.

These are deliberately bounded templates, not a general language
entailment system. They do not reconstruct an implicit name binding or
decide arbitrary unstated ownership. The original 100 lexical queries
remain unchanged (86/86 required rows, 20/20 empty), and all 160 opened
variation probes now pass (48/48 permission checks unchanged, last
three previously missed probes fixed). 61 portable Swift tests pass.
Native revalidation is pending for these new changes.

## Measured replay, 24 opened questions

| Method | Exact | Relevant | Returned | Overall precision | Correct empty |
|---|---:|---:|---:|---:|---:|
| Actual Qwen proposals alone | 21/24 | 15/17 | 17 | 88.24% | 11/11 |
| Original rule rank on proposals | 20/24 | 12/17 | 12 | 100% | 11/11 |
| Original strict typed proposals | 13/24 | 2/17 | 2 | 100% | 11/11 |
| Intermediate full lexical rank (location/color fixes) | 15/24 | 13/17 | 22 | 59.09% | 5/11 |
| Revised full lexical rank (actuality, variety, income fixes) | 21/24 | 13/17 | 14 | 92.86% | 11/11 |
| Revised rank on proposals | 21/24 | 13/17 | 13 | 100% | 11/11 |
| Revised strict typed proposals | 14/24 | 5/17 | 5 | 100% | 11/11 |
| Revised whole-scope lexical/Qwen agreement | 20/24 | 12/17 | 12 | 100% | 11/11 |

The saved replay was run before the final independent provenance-only
correction; none of its 24 queries uses the new provenance grammar.
The one false row in revised full lexical retrieval is an unrelated
record for a question about how volunteering started. Both ranked and
strict proposal methods correctly reject the wrong seedlings subject
and the mere purchase without a price. The missing tool-description
binding, paraphrase involving the tram pass, and one onset question
remain unresolved in at least one path. None of the proposal methods
meets the 90% recall requirement. The rank-on-proposal result is not a
deployment recommendation; strict admission is substantially incomplete.

[Exact replay result](DOT_COMPACT_PROPOSAL_REPLAY.json).
Run `python3 -B scripts/dot_proposal_replay.py --output /tmp/replay.json`
on the tested Swift toolchain (portable sandbox adapter). The historical
probe script uses the same pinned local model and frozen historical
questions to test whether these preliminary results generalize. It
keeps partial progress separate from a complete score and does not
automatically retry. No Qwen integration in production, no change to the
four-row context allowance or authorization scope.
