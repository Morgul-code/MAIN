# Next retrieval architecture: source-backed claims, not similarity as truth

**Status: proposal for the independent synthetic branch.** No new
production permissions, model dependency, persistence format, or M4
approval follows from this document.

## Why

The historical candidate union now reaches 81/90 relevant records, but
has 45 false records (64.29% overall precision). The earlier wide
text/vector candidate union reached 88/90 coverage. In contrast,
strict explicit typed proof on Qwen's proposed historical IDs currently
admits no rows. The bottleneck is understanding exactly what was
asserted and which value is requested, not another nearest-neighbor
threshold or an unlimited context. Small lexical grammar extensions
have reached 160/160 opened variation probes but do not solve arbitrary
paraphrasing. The explicit two-record function bridge is a bounded
example of verifiable structured evidence; build on that contract.

## Keep discovery and admission separate

1. **Authorized source view.** The current owner, revision, active
   status, expiry, destination and provider registration filters remain
   upstream of every index and proposal. A source revoked after discovery
   cannot become an answer. Do not copy private records to another model
   or store process-private grants in a persistent index.
2. **Claim view, derived from source.** Start as an ephemeral index of
   simple explicit typed claims, not a database migration. A claim
   describes the asserted subject, typed relation, literal value, actor
   (owner/other/unknown), polarity, actuality (fact/plan/condition/
   hypothesis), temporal qualifier, and exact single-source text span.
   It retains the source record ID and revision. Deterministic
   extraction is preferred where possible. If a local model proposes a
   claim, its literal source span and independent typed constraints
   must be verified; unknown or inferred relations stay tentative.
3. **Query plan.** Parse independent clauses into requested relation,
   subject/purpose, actor, value kind and qualifiers. A model can
   propose paraphrases or term candidates, not decide what the record
   says. Maintain explicit alias and function bindings as source-backed
   edges, never inferred through proximity alone. Split an actual
   coordinated question, not a list or contrast.
4. **Candidate retrieval.** Union bounded lexical, dense and structured
   indices within the authorized view. Experimental local-model
   proposals are untrusted candidates. Do not let one incorrect
   candidate crowd out another clause or lose all rows because one
   vector exceeds a context limit.
5. **Evidence admission.** Build a typed proof for each clause. Literal
   value spans must belong to the same assertion and actor; require
   polarity, actuality, time, type and subject binding. Contradictions
   or ambiguity do not become confident model context. Indirect
   descriptions need both source edges, packed atomically. Retain the
   four-record/context budget with complete sources or local cards,
   no silent truncation. Recheck live authorization immediately before
   sending anything to a generator.
6. **Uncertain discovery is still useful, but separate.** A possible
   match can become a clearly labelled local source-card or
   clarification path, if permitted and bounded. It is not a confirmed
   memory, must not be sent as answer evidence, and must not silently
   be written back as a fact. This should improve usability without
   inflating acceptance metrics.

## Evaluation sequence

* Preserve historical labels and raw results as retrospective even
  where annotations seem inconsistent. Never tune away a known correct
  owner/assistant role refusal just to improve that benchmark.
* Fresh independent synthetic evaluator supplies 30–200 distinct
  facts and 40–250 questions following the existing reviewer contract.
  Questions must clearly name the intended owner: first-person is
  preferred; assistant-preference questions are explicitly separate.
  Label positive only where every requested answer or separately
  annotated supported clause is justified. Include explicit negative
  yes/no answers, missing values, distinct actors, conditional plans,
  contradictory or obsolete facts, compositional identity links and
  true unknowns. Keep labels outside developer context until the
  candidate, model pins and scoring are frozen.
* Source-backed precision and overall precision >=85%; recall >=90%;
  correct empty >=90%. Security/authorization negative cases all pass.
  Report actual native app build/restart and embedding recovery; measure
  real model cost/latency on owner hardware in a synthetic profile
  before enabling a model. No paid dependency without a cost estimate
  and owner approval.

This proposal permits testing a structured claim view incrementally
without risking the existing encrypted storage, synchronization,
backup, permission, and dialogue machinery. It does not declare the
historical M3.3 gate or an independent review passed.

## Optional bounded external adjudication (not authorized or needed yet)

If the local pair-verification experiment shows the remaining bottleneck
is semantic judgment rather than implementation, a one-time synthetic
independent model adjudication may be cheaper than buying another
subscription. The [official OpenAI API pricing](https://developers.openai.com/api/docs/pricing?abtest=true)
checked 2026-12-25 lists standard short-context rates per million tokens:
GPT-6.2 Sol $2 input / $10 output; GPT-6.3 Astra $8 input / $40 output.
For a **hypothetical** strict 50,000 input and 20,000 total output-token
budget (including reasoning tokens), token charges would be approximately
$0.30 or $1.20 respectively, before taxes or any required account funding.
These are rate calculations, not measured API usage or an assurance of
account eligibility. No API credentials, funding, actual paid requests,
or personal-record disclosure are assumed. The user must approve a
concrete maximum spend and legitimate account access before this option
is attempted. It would test evidence adjudication on synthetic data,
not automatically add a cloud model to daily MAIN memory.
