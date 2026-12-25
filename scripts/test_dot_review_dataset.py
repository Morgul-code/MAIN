#!/usr/bin/env python3
"""Synthetic schema/score unit tests; no model, runner, or network."""
import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from dot_review_dataset import validate, read_dataset, query_only, review_result

CANDIDATE="a"*40
MODEL="b"*64

def fixture():
    cases=[{"q":f"Что известно о синтетическом предмете {i}?", "ids":[i],"group":"single"} for i in range(12)]
    cases += [{"q":f"Что известно о двух предметах {i} и {i+1}?", "ids":[i,i+1],"group":"compound"} for i in range(8)]
    cases += [{"q":f"Каково отсутствующее свойство {i}?", "ids":[],"group":"missing"} for i in range(10)]
    cases += [{"q":f"Что известно о неизвестном предмете {i}?", "ids":[],"group":"unseen"} for i in range(10)]
    return {"author":"synthetic format test","candidate":CANDIDATE,
            "facts":[f"Синтетическое свидетельство {i}" for i in range(30)],"cases":cases}

def lines(data):
    return "\n".join(f'DOTRETRIEVE {i} 1000 0 {json.dumps(c["ids"])}' for i,c in enumerate(data["cases"]))

class ReviewTests(unittest.TestCase):
    def test_hash_and_no_labels_in_input(self):
        data=fixture()
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"review.json"
            raw=json.dumps(data).encode()
            p.write_bytes(raw)
            sha=hashlib.sha256(raw).hexdigest()
            self.assertEqual(read_dataset(p,sha,CANDIDATE),data)
            with self.assertRaises(ValueError): read_dataset(p,"c"*64,CANDIDATE)
            with self.assertRaises(ValueError): read_dataset(p,sha,"c"*40)
        staged=query_only(data)
        self.assertEqual(set(staged),{"facts","cases"})
        self.assertTrue(all(set(c)=={"q"} for c in staged["cases"]))

    def test_invalid_facts_counts_questions_ids_and_groups(self):
        for change in (
            lambda d:d["facts"].pop(),
            lambda d:d["facts"].__setitem__(1,d["facts"][0]),
            lambda d:d["cases"].__setitem__(1,d["cases"][0]),
            lambda d:d["cases"][0].update(ids=[True]),
            lambda d:d["cases"][0].update(ids=[300]),
            lambda d:d["cases"][12].update(ids=[0,0]),
            lambda d:d["cases"][0].update(group="unseen"),
            lambda d:d["cases"].pop(),
            lambda d:d.update(secret="not allowed"),
        ):
            data=fixture(); change(data)
            with self.assertRaises(ValueError): validate(data,CANDIDATE)

    def test_complete_predictions_and_smoke_cannot_pass(self):
        data=fixture(); log=lines(data)
        result=review_result(data,log,candidate=CANDIDATE,corpus_sha=MODEL,model=MODEL)
        self.assertTrue(result["gate_passed"])
        self.assertFalse(result["independence_verified_by_runner"])
        smoke=review_result(data,log,candidate=CANDIDATE,corpus_sha=MODEL,model=MODEL,smoke=True)
        self.assertFalse(smoke["gate_passed"])
        for bad in (log.rsplit("\n",1)[0], log+"\nDOTRETRIEVE 0 1 0 [0]",
                    log+"\nDOTRETRIEVE malformed",log.replace("DOTRETRIEVE 0 1000 0 [0]","DOTRETRIEVE 0 1000 0 [true]")):
            with self.assertRaises(ValueError): review_result(data,bad,candidate=CANDIDATE,corpus_sha=MODEL,model=MODEL)

    def test_clarification_not_correct_empty_and_false_rows_gate(self):
        data=fixture(); log=lines(data)
        for i in range(20,25):
            log=log.replace(f"DOTRETRIEVE {i} 1000 0 []",f"DOTRETRIEVE {i} 1000 1 []")
        result=review_result(data,log,candidate=CANDIDATE,corpus_sha=MODEL,model=MODEL)
        self.assertEqual(result["metrics"]["correctEmptyCount"],15)
        self.assertFalse(result["gate_passed"])
        log=lines(data)
        for i in range(20,22):
            log=log.replace(f"DOTRETRIEVE {i} 1000 0 []",f"DOTRETRIEVE {i} 1000 0 [26,27,28,29]")
        result=review_result(data,log,candidate=CANDIDATE,corpus_sha=MODEL,model=MODEL)
        self.assertTrue(result["metrics"]["passed"])
        self.assertFalse(result["metrics"]["overallSafetyPrecisionPassed"])
        self.assertFalse(result["gate_passed"])

if __name__=="__main__":
    unittest.main()
