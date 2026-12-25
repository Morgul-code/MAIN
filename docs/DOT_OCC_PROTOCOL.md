# Grounded QA model diagnostic (25 December 2026)

Distinct from the rejected generic Qwen3:1.7b verifier and relevance
cross-encoder: evaluate publisher's [OCC-RAG-2B GGUF](https://huggingface.co/occ-ai/OCC-RAG-2B-GGUF)
trained for evidence-based answers and explicit UNANSWERABLE, including
Russian. Apache 2.0, revision c64423b0283e30640bafd5514235d6a450a99708,
Q4_K_M file size 1285201440 and SHA256
2ef3b6483f47632c09c6c212e9c10829250861141dd9bd67f33427d89101f7a9.
Publisher's metrics are not independent; quantized variant performance
was not measured in the model card. Use verified local Ollama 0.40.25
release (Linux AMD64 tar SHA256 48dae470e2cf4a5d42d36dcf8a9364facef4bd277bf2a7a5e7518a9991d4ef99),
import from verified local GGUF, no hosted inference or remote code.

Freeze 12 new synthetic questions first, alternating six answerable and
six unanswerable. Two positives are compound; all have four candidate
rows. Use the publisher's raw source-numbering prompt; state that first
person records belong to the diary owner. No target IDs or expected
answers sent to model. Greedy temperature 0, 2048 context and 512-token
maximum, one request per question, 70-second request and 480-second total
budget (partial runs remain partial). Accept only final JSON with exact
schema, status and unique in-range IDs; invalid or truncated output does
not count as correct empty. No model thinking or raw response saved;
only final answer, cited IDs, validity, latency and token count. Check
actual answer independently against its cited rows in addition to
strict source metrics and fixed substring answer checks. No threshold
adjustment after inference. Require completion, >=85% overall precision,
>=90% relevant recall, >=90% correct empty, correct source-supported
answers and practical latency (median <=20 s) before considering it a
candidate. Never treat this developer test as independent acceptance.
No authorization or app integration; any positive result still needs
native latency, separate permission and new independent annotation.
