# Specialized grounded QA: bounded runtime failure

Frozen corpus, script and protocol in commit
2e0cce54d60507a2845b5c42a6e8ea31baf68ad3 before first inference.
Verified publisher GGUF SHA256, exact imported model layer, actual local
Ollama 0.40.25 pinned archive checksum, local loopback only with
cloud disabled. The model successfully loaded and started generation.
The first question had four synthetic candidates (115 input tokens);
111 prompt tokens processed in 4.48 seconds. At the fixed 70-second
request deadline the runner still had not produced a complete result:
222 generated tokens, roughly 3.92 tokens/s overall in runner timing.
HTTP request ended at 70s and the runner canceled the task. The earlier
manifest-path check initially failed because this runtime stores
manifests in manifests-v2; the actual model layer was then rechecked
before inference.

**0/12 complete** under the frozen protocol. No answer-quality metric
can be computed, and no invalid, truncated or timed-out result is counted
as correct empty. [Results](DOT_OCC_RESULTS.json) contain only metrics;
no raw model reasoning or partial output was retained. This is measured
Linux CPU latency, not a MacBook performance measurement. The test does
not establish whether this model answers correctly on faster hardware.
Do not integrate it as a synchronous real-time verifier based on these
results. No further reruns or threshold/prompt tuning on this corpus.

No app source, authority, acceptance label, real data or paid service was
used in this exploratory test. The historical M3.3 gate remains failed.
