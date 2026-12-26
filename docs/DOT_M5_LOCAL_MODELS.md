# M5.3 — Offline model selection

The model settings now offer three explicit pinned local choices: Qwen3 1.7B (existing), Qwen3.5 4B (~3.3 GB) and Qwen3.5 9B (~6.6 GB). The 4B option is a practical first experiment for the 16 GB Mac; the 9B option may be slower or memory-constrained. Actual speed, stability and model quality on that Mac are not established by these tests.

Qwen3.5 model manifests were retrieved from the public Ollama registry on 2026-12-26. SHA-256 for 4B: `d8b0f5e9760cd1682034f292d7ef72ec46f432149be0df7574bf2d6e92e38c04`; 9B: `56671c2ab9385f9cfcb404638e32cd62d88e3501d44822208363c010179a3c90`. See [Ollama model family](https://ollama.com/library/qwen3.5). The original 1.7B pin remains unchanged.

To install a desired model on the Mac, first start the existing isolated MAIN Ollama server if necessary (`scripts/local.sh serve` in a separate terminal; not a second server if MAIN has already started it). Then run `scripts/local.sh pull qwen3.5:4b` (or `qwen3.5:9b`). The script checks required manifest digest before the download and after installation, and skips an already pinned installation. Choose and check the connection in model settings. No model is downloaded automatically.

The selected model is retained in the encrypted profile and must be present in the loopback server catalog with the exact digest before text can be sent. A missing/updated tag is rejected, not substituted with a different local or remote model. Ordinary and typed-action requests use the same selected model. Cloud Ollama is disabled as before. No paid inference or account needed once the approved weights are installed. This is a text-only route; local vision remains disabled until separate validation.

OpenCode Console free chat models are explicitly limited to OpenCode clients by [its inference API documentation](https://opencode.ai/docs/console/api/inference); a direct third-party integration is not assumed to be available.

Portable request/selection checks use fake transport only. Native preference persistence and actual macOS build are separate tests; no new model performance result is claimed.
