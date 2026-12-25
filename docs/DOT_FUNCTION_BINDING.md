# Explicit function-to-object evidence bridge

A direct source can describe a tool by its use, while its storage is
recorded separately. Treating the second record as proof without the
first would invent the identity. The existing named-alias mechanism
covers explicit "X называется Y" forms, but not a compact owner
function statement.

The new bounded path admits a two-record group only for an explicit
storage question about a described instrument/device/item, e.g.:

- "Где я храню инструмент для измерения температуры?"
- "Для измерения температуры я использую термометр."
- "Свой термометр я храню в футляре."

The purpose has at least two meaningful tokens, all present in the
literal purpose phrase from the first source. The tool name must be an
explicit object of the first-person use predicate. Exactly one binding
across the authorized factual scope is required. The second source must
be a single explicit owner storage assertion with the same grammatical
object (not a mere mention, e.g. a case **for** the tool), explicit
location, no uncertainty/negation, and no competing proven property.
The existing typed object-location verifier applies. A different
owner, missing or revoked source, conflicting tool or property,
hypothetical/negative use, accessory instead of tool, or fuzzy name
does not qualify.

The bridge is used only when ordinary/direct proof is absent. Both
source records remain atomic and participate in the existing compound
budget; neither becomes a partial answer. No model invocation, storage
format, new permission, or more than four selected records.

Reproduced prior deficiency: on the exact new test with f8946ea's
MemoryRanker, the single lookup returned no records, and the compound
lookup returned only the unrelated direct backpack fact (three failed
assertions). With the revised bridge, both records appear together,
the compound also contains its direct third record, and absent/revoked,
ambiguous and mismatching source checks pass. The 62-test portable suite
passed, and the unchanged original 100 lexical cases / 160 variation
probes pass. This does not claim that arbitrary paraphrases or the
implicit clock-tool description from the compact test have been solved.
It is an explicitly verifiable class of indirect retrieval.

A separate venue refinement restricts event location noun endings,
so "в домашнем расписании" or "в клубном расписании" is not mistaken
for a physical venue. Native confirmation and real model regression
are still pending for this candidate.

The first real portable hybrid run after extending typed answerability
completed historical 69/90 and 71/108 exact, with the original 22/36
empty and 74.19% overall precision. It found a single regression in
the third development set: "Какой редактор я использую?" failed to
recognize the directly asserted "Я работаю в редакторе Krita."
(47/48 exact rather than 48/48). A general digital-tool-use template
now allows a first-person explicit "работаю в/на/с" relation for a
named editor/program/application/browser/development environment,
with the same requested subject, not a different user, negated
action or arbitrary workplace. The amended regression tests pass.

Further real portable runs confirmed the digital-editor correction
(48/48 third development), and exposed two other answerability
regressions on the opened development sets: a named DBMS used in a
named project can be stated as "используется PostgreSQL" without the
generic noun "СУБД", and a favorite grape variety is distinct from
a cultivated variety. These now have bounded typed relation and
explicit value checks. The already-known sweet-type and inherited
pronoun misses are also addressed: explicit owner preference for
a stated sweet class requires actual preference and class membership;
a carried exact named subject in a typed clause may use unique direct
proof even outside the dense window. A second eligible proof still
blocks fallback, and revocation tests pass. No broad similarity-only
authorization or historical label changes. 64 portable tests in 11
suites pass, the 100 legacy lexical queries and opened 160/160 matrix
are unchanged. Full real hybrid revalidation after the final changes
and native validation remain pending.

Final actual c078 real portable hybrid validation completed all four
corpora with pinned Ollama/EmbeddingGemma and Swift 6.4.2. The historical
run remained 71/108 exact, 69/90 relevant, 69/79 positive precision,
69/93 overall precision, 22/36 correctly empty; not acceptance.
The three previously opened development corpora now all match:
72/72, 58/58, 48/48, totaling **178/178 exact**, 145/145 relevant records,
68/68 correct empty, zero false rows. The resumed independent second
and third corpus runs were necessary after the executor disconnected
during the original second run; neither of the already completed
corpora was repeated. This is portable actual model verification,
not new independent native acceptance. See
[all final actual metrics and stage counts](DOT_C078_PORTABLE_HYBRID.json).
