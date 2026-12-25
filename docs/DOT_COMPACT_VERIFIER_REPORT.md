# Compact local evidence-selector experiment

Actual pinned Ollama 0.40.25 running Qwen3.5:4b-q4_K_M, CPU only, offline
(no cloud, no account, no paid API). Model manifest SHA256
d8b0f5e9760cd1682034f292d7ef72ec46f432149be0df7574bf2d6e92e38c04,
all manifest layers verified. Publisher
[Qwen3.5-4B](https://huggingface.co/Qwen/Qwen3.5-4B) Apache-2.0;
[local quantized model](https://ollama.com/library/qwen3.5:4b-q4_K_M).
This is a candidate selector, not independent retrieval acceptance or a
trusted fact-verification authority.

## Protocol

Fresh developer-authored synthetic fixture frozen before first inference:
32 short records, 24 questions in four blocks, SHA256
c1a67a8c1bec2d1de256e04540447b5850c6225628efbf927607064736a5d847.
Each inference receives all 32 numbered synthetic records and six
questions, no expected indices, prior ranking or scores. 17 relevant
record IDs, 11 questions contain no recorded answer. A partial compound
question is scored only on its recorded part. The selector is told to
distinguish owner/other actor, plan/fact, direction, time, missing value,
negation and topical similarity. Strict JSON schema bounded to four
distinct in-range IDs per question. External validation of shape; no
automatic retries. No generated answer text is accepted or stored.
An initial harness error occurred before any inference (HTTPConnection
does not implement a context manager); after fixing resource closure,
each block was submitted once.

## Actual results

| Metric | Value |
|---|---:|
| Valid JSON questions | 24/24 |
| Exact selected IDs | 21/24 |
| Relevant IDs selected | 15/17 |
| Precision | 15/17 (88.24%) |
| Recall | 15/17 (88.24%) |
| Correctly empty questions | 11/11 |

Block elapsed 76.16, 31.20, 35.69 and 37.01 seconds (includes local
runtime, initial load and prompt processing). Generated 40, 46, 43 and
44 tokens; prompts 1000, 987, 992 and 985 tokens. Reused common prefix,
so per-block times are not isolated interactive latency. Physical Mac
performance has not been measured.

Three errors: it omitted the identity-link record for an indirectly
described clock tool, incorrectly added a purchase-without-price record
to a question asking for price, and confused the location of that
tool with berry seedlings. All eleven fully unanswerable questions
were empty, yet two unsupported row selections occurred in positive
queries. No proposal can therefore be directly used as authorized
evidence. Retain the output index lists in DOT_COMPACT_VERIFIER_RESULT.json
for testing a separate deterministic evidence verifier. Do not tune
the prompt on this opened fixture and claim independent accuracy.

Compared with the NLI experiment, this is a promising candidate
discovery assistant but remains unintegrated. The next step is strict
per-clause source validation with partial-proof handling and unfounded
subject rejection, then a different frozen review set. Preserve local
fallback, permissions, source provenance and final context budget.
