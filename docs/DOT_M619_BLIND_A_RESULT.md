# Fresh synthetic A — result (frozen, no tuning)

Date: 27 December 2026, 06:28 MSK.

Source frozen before authoring: [e1bf8df5](https://github.com/Morgul-code/MAIN/commit/e1bf8df5e731335d4661cf7c0bdaee827d2173ee).
Corpus: 64 invented individual facts, 68 questions, SHA256 `0a1da09c959fd662c350fc0db30d82ef99da9b30322bb96173eb749cc05f1dfa`.
[Predeclared audit](DOT_M619_BLIND_A_REVIEW.md). Author and separate reviewer had no implementation/predictions.
[Actual macOS isolated run](https://github.com/Morgul-code/MAIN/actions/runs/52048849896), job 160934821603, pinned Ollama 0.40.25 and EmbeddingGemma digest 85462619ee721b466c5927d109d4cb765861907d5417b9109caebc4e614679f1. Verified real embedding; no cloud LLM or private data. The test process completed; the quality gate correctly failed.

| Metric | Required | Original frozen 68 |
|---|---:|---:|
| Positive precision | 85% | 56/57 = 98.25% |
| Overall precision | 85% | 56/66 = 84.85% |
| Required evidence recall | 90% | 56/77 = 72.73% |
| Correct empty without unnecessary clarification | 90% | 16/26 = 61.54% |
| Exact cases | diagnostic | 44/68 |
| Single exact | diagnostic | 19/24 |
| Compound exact | diagnostic | 9/18 |
| Compound evidence recall | diagnostic | 37/53 = 69.81% |

Median measured retrieval time: 1.136 s; first/cold observation 78.19 s on the CI runner. This is not a MacBook Air user-device latency measurement.

## Predeclared sensitivity (same predictions, no rerun)

Rows 22 and 39 had duplicate/alternate evidence flagged by a reviewer **before** any predictions. The author labels remain unchanged. Excluding only those two rows as predeclared yields 54/72 recall = 75.00%, 54/55 positive precision = 98.18%, 54/64 overall precision = 84.38%, identical 16/26 correct empty, 43/66 exact. Still fails the same quality requirements. No labels or thresholds have been adjusted to fit results.

## Conclusion

The new corpus shows significant lack of compound completeness and correct absence detection. This is a separate fresh code-blind synthetic test and independent label review, not external human review. M3.3 stays open. It is not safe to claim general memory accuracy from high positive precision alone. The verified application preview build and OpenRouter transport can be tested using synthetic nonpersonal data; memory quality release is a separate gate.
