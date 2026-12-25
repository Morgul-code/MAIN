# Same disputed pairs, larger local Qwen

Actual CPU-only Ollama 0.40.25 using the [official Qwen3.5 9B Q4_K_M
catalog](https://ollama.com/library/qwen3.5%3A9b-q4_K_M), frozen manifest
`56671c2ab9385f9cfcb404638e32cd62d88e3501d44822208363c010179a3c90`.
Every manifest layer checked by SHA256 before loading. Layer total
6,550,825,373 bytes. No cloud requests, paid model, account, or real
personal data. Exactly the same original 32 disputed pairs, same prompt,
zero temperature, JSON schema, six batches, no retry. All six valid
(32/32 decisions); raw exact source quotes in
`DOT_HISTORICAL_PAIR_ADJUDICATION_9B.json`.

| Model | Labelled true accepted (12) | Labelled false accepted (20) | Recall | Precision | Total wall |
|---|---:|---:|---:|---:|---:|
| Qwen3.5 4B Q4_K_M | 6 | 2 | 50% | 75% | 331.89 s |
| Qwen3.5 9B Q4_K_M | 6 | 4 | 50% | 60% | 528.45 s |

Exact quote validation did not change either model's counts. The larger
model obtains two labelled positives missed by 4B but loses two earlier
positives, not a free precision or recall improvement. Wrong-subject
examples include generic rocks as sedimentary rock analysis, frozen
berry juice as proof of the reason for preserving fruit, and ownership
of a telescope as evidence it was handmade. One labelled negative about
publishing work remains plausibly under-annotated; original labels are
unchanged. All this is an opened diagnostic, not independent review.

**Reject 9B as authoritative evidence verifier**. It is also ~1.59x
slower in this particular CPU experiment (not a MacBook performance
measurement). More parameters and exact quotes do not fix unsupported
conclusions. Do not spend money simply to repeat this comparison; if
an external stronger adjudicator is later proposed, specify measurable
benefit and independently secure exact spending authorization. The
current application does not use either model for memory admission.
