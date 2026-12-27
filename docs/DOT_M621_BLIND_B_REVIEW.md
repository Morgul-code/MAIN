# M6.21 synthetic independent B — review frozen before predictions

Candidate: `8bc391f774b62795eb84d6cc9eb239066d2f0182`.
Corpus commit: `d0b6decce1fa688ca9b4c6bfe9c67fd3fa2f3d9a`.
Corpus SHA-256: `31542578c0713ca70f373d9ea065e59a6873ebfcfbb681736e76cc5f029e9e02`.
Author was isolated from candidate code, real data, prior predictions and metrics; second reviewer inspected only this JSON and did not edit labels. This is model-assisted independent synthetic review, not external human acceptance.

68 fictional facts, 76 questions (24 single,20 compound,16 missing,16 unseen), 80 expected links. All 32 negatives correctly require empty results.

Predeclared review before inference:
- Row 10 (zero-based): [22] describes selecting a seat; question asks actually occupying it, so strict interpretation might be unavailable.
- Row 30: [20,21,23] expected; [21,23] sufficient, since 21 explicitly names film and registration as well as time.
- Rows 2,36,39,42 are defensible under strict direct relation/qualifier criteria. Reviewer noted 2 [6] vs [4,6] explicit aunt relation; 36 [40,41,43] vs [41,43] (40 explicit bringing watch); 39 [52,53,54] vs [53,54] (52 explicit household/tracking); 42 [62,63] vs [63] (62 explicit program/pedestrian use).
- 70 entirely unflagged, 74 under strict direct-relation interpretation excluding only row 10 and 30.

Primary score immutable original rows and expected IDs. Secondary sensitivity scores remove only rows 10 and 30, and separately all 6 independently flagged rows (2,10,30,36,39,42), from the exact same predictions. No labels adjusted. No selective changes after inference. All thresholds retained. Any future algorithm tuned using this corpus must use a genuinely new independent corpus for independent acceptance.
