# M6.19 — frozen memory regression

27 December 2026, 06:35 MSK. [Run 52047677531](https://github.com/Morgul-code/MAIN/actions/runs/52047677531), job 160931080844. Exact app source e1bf8df5e731335d4661cf7c0bdaee827d2173ee, diagnostic commit 85153ad9 changes only the test-workflow branch trigger. Real local pinned Ollama/EmbeddingGemma, synthetic data only. Embedding recovery passed; all opened-development gates passed. The historical corpus remains a diagnostic failure; the workflow deliberately treats that previously opened corpus as non-gating.

| Corpus | Evidence recall | Positive precision | Overall precision | Correct empty | Exact |
|---|---:|---:|---:|---:|---:|
| Historical 108 | 79/90 (87.78%) | 97.53% | 95.18% | 34/36 | 94/108 |
| First development | 65/65 | 100% | 100% | 24/24 | 72/72 |
| Second development | 44/44 | 100% | 100% | 24/24 | 58/58 |
| Third previously opened holdout | 36/36 | 100% | 100% | 20/20 | 48/48 |
| Opened format smoke | 6/6 | 100% | 100% | 6/6 | 12/12 |

The original frozen corpus files and thresholds are unchanged. These 178/178 exact opened development questions are regression evidence only. They are **not a fresh blind acceptance**. The separately authored fresh synthetic A had 56/77 (72.73%) evidence recall and 16/26 (61.54%) correct empty, despite high positive precision; [fresh result](DOT_M619_BLIND_A_RESULT.md). The historical 79/90 also does not reach the 90% recall threshold. M3.3 stays open. No external API or real accounts were used.
