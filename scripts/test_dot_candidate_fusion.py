import unittest
from dot_candidate_fusion import compare, validate_ids

class FusionDiagnostics(unittest.TestCase):
    def test_strict_supplement_never_uses_labels_or_overflows(self):
        cases = [{"ids":[0,1]},{"ids":[]},{"ids":[2]},{"ids":[]},{"ids":[1]}]
        native = [[0],[4],[2],[],[1,2,3,4]]
        model = [[0,1],[],[3],[5],[5]]
        strict = [[1],[],[],[5],[5]]
        result = compare(cases,native,model,strict,[False,False,False,True,False])
        self.assertEqual(result["qwen_additional_relevant"],1)
        self.assertEqual(result["qwen_additional_false"],3)
        self.assertEqual(result["strict_supplement_adds"],1)
        self.assertEqual(result["qwen_union_exceeds_four"],1)
        self.assertEqual(result["metrics"]["strict_supplement_diagnostic"]["tp"],4)
        self.assertEqual(result["metrics"]["native"]["correct_empty"],0)
        self.assertEqual(result["metrics"]["native"]["clarifications"],1)

    def test_bad_ids_and_incomplete_predictions_rejected(self):
        for bad in ([[0,0]],[[True]],[[-1]],[[7]],[],[[0,1,2,3,4]]):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                validate_ids(bad,1,6)
        self.assertEqual(validate_ids([[0,1],[]],2,6),[[0,1],[]])

if __name__=="__main__":
    unittest.main()
