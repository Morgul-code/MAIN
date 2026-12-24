# Interrogative slots and typed measurements (development)

Candidate `3eb6f39f8e4ad62c4f42cade51f45849cbce5478`. The two previously opened
synthetic corpora are regressions, not external acceptance. No labels or
thresholds were changed.

Changes:
- Time interrogatives take precedence over incidental attribute words.
- Numeric slots accept unit-bearing digits and Russian number words; clock
  reading is not duration. Explicit measurement subjects narrow candidate proof.
- Onset requires an onset statement, not an ordinary recurring activity. An
  explicitly different person's action does not answer an owner's onset question.
- Restricted class questions require a category/member and requested action.
  The small category vocabulary covers common examples, not general ontology.
- Legacy facet regexes delegate typed values to the verifier, keeping independent
  subject, owner, donor and authorization constraints.

Linux isolated diagnostics: 18/18 lexical tests; historical M3.1 lexical
regressions 86/86 records and 20/20 empty. Real local EmbeddingGemma with verified
pinned Ollama: third development corpus 48/48 exact, 36/36 recall, 36/36
precision and 20/20 correct empty. Second corpus 56/58 exact, 42/44 recall,
42/42 precision, 24/24 empty. No false rows in either. Two positive omissions
remain on second corpus; no independent quality claim. Native regression
workflow 51686209825 is executing; step 5 reported failure, raw logs not yet
available as of writing. Native signature, restart and full gate unconfirmed.

Limitations: rule-based verification cannot prove arbitrary relations or
attribute scope for every sentence. Class membership requires explicit text or
a limited vocabulary. Before independent acceptance, freeze the candidate and
have previously unseen queries and labels reviewed independently; do not
continue tuning on the test set. Original native security and recovery gates
remain separate. No real data, account, money, or hosted API used.

## Completion of the run

First opened development corpus: 72/72 exact, 65/65 records, 24/24 valid
empty. Combined three first-person development sets: 176/178 exact,
143/145 retrieved relevant records (98.62% recall), no false records,
68/68 correct empty. These figures are retrospective, not independent.

Original frozen M3.3: 64/90 relevant records (71.11% recall), 64/72 positive
precision (88.89%), 64/86 overall precision (74.42%), 22/36 correct empty
(61.11%), 66/108 exact. Original baseline was 72.22% recall, 87.84% positive
precision, 61.11% correct empty. **Historical gate remains failed.**
Its paraphrased second-person queries include indirect references and some
ambiguous/weakly entailed labels; do not treat these as permission to conflate
the assistant and the owner. The dataset remains unchanged. Need genuinely
independent annotation and evaluation of a broader semantic evidence method.

Native run 51686209825: 188 tests, one failed assertion in
`NaturalLanguageTests.retrievalOnLargerSyntheticProfile`; original baseline
159 tests, four issues. Native release bundle, signature, and synthetic restart
passed. Real hybrid step skipped after unit failure. The failed performance
fixture asked when a meeting occurs but contained no time. That is a conflict
with explicit missing-value verification. The subsequent test-only change
retains the 500-row performance case with stated date, and adds a separate
500-row check requiring empty retrieval if no date is stated. The original
frozen corpus, scoring, and production code remain unchanged.
