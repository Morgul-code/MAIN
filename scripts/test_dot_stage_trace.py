import unittest
from pathlib import Path
from dot_stage_trace import stage_report, instrument_ranker

class StageReportTests(unittest.TestCase):
    def test_trace_anchor_preserves_function_fallback(self):
        path = Path(__file__).resolve().parents[1] / "app/Sources/MainCore/MemoryRanker.swift"
        source = path.read_text()
        trace = instrument_ranker(source)
        self.assertIn('print("DOTSTAGE"', trace)
        self.assertIn('print("DOTPACK"', trace)
        self.assertEqual(source.count('if let group = describedStorage(clause, rows)'), trace.count('if let group = describedStorage(clause, rows)'))
        self.assertIn('guard !candidates.isEmpty || !directFallback.isEmpty else {', trace)

    def test_loss_accounting_and_gated(self):
        data = {"facts": ["a", "b", "c", "d", "e", "f", "g"],
                "cases": [{"ids": list(range(7)), "group": "pair"}, {"ids": [0], "group": "single"}]}
        trace = (
            'DOTSTAGE 0 {"raw":[1,2,3,4,5,6],"prefilter":[2,3,4,5,6],"candidates":[3,4,5,6],"proof":[4,5,6],"top20":[0,1,2,3,4,5,6]}\n'
            'DOTPACK {"grouped":[5,6],"packed":[6]}\n'
            'DOTRETRIEVE 0 1 1 []\nDOTGATED 1\nDOTRETRIEVE 1 1 0 []'
        )
        result = stage_report(data, trace)
        self.assertEqual(result["coverage"]["expected"], 8)
        self.assertEqual(result["coverage"]["final"], 0)
        self.assertEqual(result["missing_by_stage"], dict.fromkeys([
            "candidate_union", "prefilter", "relevance_gate", "evidence_verification",
            "post_proof_ranking", "packing", "final_clarification_or_payload", "query_not_eligible"], 1))
        self.assertEqual(result["clause_counts"], {"pair:1": 1, "single:0": 1})

    def test_prefilter_must_pass_on_same_clause(self):
        data = {"facts": ["a"], "cases": [{"ids": [0]}]}
        trace = (
            'DOTSTAGE 0 {"raw":[0],"prefilter":[],"candidates":[],"proof":[],"top20":[0]}\n'
            'DOTSTAGE 1 {"raw":[],"prefilter":[0],"candidates":[],"proof":[],"top20":[0]}\n'
            'DOTPACK {"grouped":[],"packed":[]}\nDOTRETRIEVE 0 1 0 []'
        )
        self.assertEqual(stage_report(data, trace)["missing_by_stage"], {"prefilter": 1})

    def test_incomplete_duplicate_and_out_of_range(self):
        data = {"facts": ["a"], "cases": [{"ids": [0]}]}
        valid = 'DOTSTAGE 0 {"raw":[0],"prefilter":[0],"candidates":[0],"proof":[0],"top20":[0]}\nDOTPACK {"grouped":[0],"packed":[0]}\nDOTRETRIEVE 0 1 0 [0]'
        self.assertEqual(stage_report(data, valid)["coverage"]["final"], 1)
        for trace in ["", valid + "\n" + valid, valid.replace("[0]", "[1]"),
                      "DOTSTAGE 1 {}\n" + valid, "DOTRETRIEVE 0 1 0 [0]"]:
            with self.subTest(trace=trace), self.assertRaises(ValueError):
                stage_report(data, trace)

if __name__ == "__main__":
    unittest.main()
