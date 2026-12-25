#!/usr/bin/env python3
"""Replay frozen synthetic local-model proposals through actual Swift rules.
No model inference, no production authority, no private data. Opened diagnostic only.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
from portable_retrieval import ROOT, CORE, between, prepare

FIXTURE = ROOT / "docs/DOT_COMPACT_VERIFIER.json"
RESULT = ROOT / "docs/DOT_COMPACT_VERIFIER_RESULT.json"

SWIFT = r'''
import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct ProposalReplay {
    struct Case: Decodable { let q: String; let proposals: [Int] }
    struct Fixture: Decodable { let facts: [String]; let cases: [Case] }
    @Test func replay() throws {
        let path = try #require(ProcessInfo.processInfo.environment["DOT_PROPOSAL_INPUT"])
        let input = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath:path)))
        let f = Examples()
        let rows = try f.snapshot(input.facts.map { Draft($0) }).records
        let index = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.element.id, $0.offset) })
        for (i, c) in input.cases.enumerated() {
            let permitted = PersonalContext.allowed(c.q, records: rows, mode: .local, audience: nil, now: f.now)
            let proposals = Set(c.proposals)
            let candidates = permitted.filter { proposals.contains(index[$0.0.id]!) }
            let ranked = MemoryRanker.rank(c.q, candidates, f.now, cached: [:], similarities: [:])
            let full = PersonalContext.select(c.q, permitted, .local, nil, f.now, cached: [:], similarities: [:])
            let fullIDs = full.ids.compactMap { index[$0] }
            var strictGroups: [MemoryRanker.EvidenceGroup] = []
            var prior = Set<String>()
            for segment in MemoryRanker.clauses(c.q) {
                let proof = EvidenceSufficiency(segment.normalized, inherited: prior)
                prior = proof.subject
                let checks = SearchTerms.Requirements(segment.normalized, typedRelation: proof.relation)
                // No support for untyped clauses or inferred aliases. A
                // proposed row does NOT establish evidence of its own.
                guard proof.relation != nil, !proof.subject.isEmpty else { continue }
                let direct = permitted.filter { _, draft in
                    let terms = SearchTerms(draft)
                    return draft.kind == .fact && proof.subject.isSubset(of: terms.words) &&
                        checks.permits(terms) && proof.permits(terms)
                }
                // Refuse conflicting/competing evidence even if Qwen didn't
                // nominate it. This is eligibility, not a conflict resolver.
                guard direct.count == 1, let row = direct.first,
                    proposals.contains(index[row.0.id]!) else { continue }
                strictGroups.append(.init(required:[.init(record:row.0, data:row.1, score:1, matched:[])], optional:[]))
            }
            let strict = MemoryRanker.pack(strictGroups)
            let result: [String:Any] = ["i":i, "ranked":ranked.hits.map { index[$0.record.id]! },
                "strict":strict.map { index[$0.record.id]! },
                "full":full.clarification == nil ? fullIDs : [],
                "agreement":full.clarification == nil ? fullIDs.filter { proposals.contains($0) } : [],
                "ambiguous":ranked.ambiguous || ranked.exceedsBudget]
            let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            print("PROPOSAL_REPLAY " + String(decoding:data, as:UTF8.self))
        }
    }
}
'''

def score(cases, predictions):
    tp = sum(len(set(c["ids"]) & set(p)) for c,p in zip(cases,predictions))
    expected = sum(len(c["ids"]) for c in cases)
    returned = sum(len(p) for p in predictions)
    pos_returned = sum(len(p) for c,p in zip(cases,predictions) if c["ids"])
    return dict(exact=sum(set(c["ids"]) == set(p) for c,p in zip(cases,predictions)),
                queries=len(cases), tp=tp, expected=expected, returned=returned,
                false_rows=returned-tp, precision=tp/returned if returned else None,
                positive_precision=tp/pos_returned if pos_returned else None,
                recall=tp/expected, correct_empty=sum(not c["ids"] and not p for c,p in zip(cases,predictions)),
                negatives=sum(not c["ids"] for c in cases))

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--disable-sandbox", action="store_true")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--historical-proposals", type=Path, help="Only complete frozen historical probe output")
    args = parser.parse_args()
    fixture_path = ROOT/"docs/M3.3_MEMORY_BLIND.json" if args.historical_proposals else FIXTURE
    result_path = args.historical_proposals or RESULT
    fixture_bytes = fixture_path.read_bytes()
    fixture = json.loads(fixture_bytes)
    result = json.loads(result_path.read_bytes())
    assert hashlib.sha256(fixture_bytes).hexdigest() == result["fixture_sha256"]
    if args.historical_proposals:
        assert result["complete"] is True and result["fixture_sha256"] == "4fab38fbd3e1baad0663f55d30273f87737e16b49dbea51c2f686efa9ddcbe4b"
        assert [b["offset"] for b in result["blocks"]] == list(range(0,len(fixture["cases"]),6))
    cases = fixture["cases"] if args.historical_proposals else [c for block in fixture["blocks"] for c in block]
    assert all(block["valid"] for block in result["blocks"])
    proposals = [p for block in result["blocks"] for p in block["answers"]]
    assert len(cases) == len(proposals)
    for p in proposals:
        assert len(p) <= 4 and len(set(p)) == len(p) and all(type(i) is int and 0 <= i < len(fixture["facts"]) for i in p)
    # Swift only sees facts, queries and model proposals; labels stay here.
    import os
    with tempfile.TemporaryDirectory(prefix="main-proposal-") as name:
        work = Path(name)
        prepare(work)
        # Keep the actual local query-level guards instead of bypassing
        # assistant-vs-owner preferences in the portable diagnostic.
        context = (CORE/"PersonalContext.swift").read_text()
        context = context.replace(between(context,"    @MainActor func permits","    private static let riskyInstruction"),"")
        context = context.replace("mode != .cloud || !Conversation.blocksRemote(question),","mode != .cloud,")
        (work/"core/PersonalContext.swift").write_text(context)
        dialogue = (CORE/"Dialogue.swift").read_text()
        with (work/"core/Support.swift").open("a") as f:
            f.write("\nenum Dialogue {\n"+between(dialogue,"    nonisolated package static func statusQuery","    @discardableResult package func send").replace("nonisolated package static","static")+"}\n")
        (work/"tests/ProposalReplay.swift").write_text(SWIFT)
        path = work/"proposal-input.json"
        path.write_text(json.dumps({"facts":fixture["facts"], "cases":[{"q":c["q"],"proposals":p} for c,p in zip(cases,proposals)]},ensure_ascii=False))
        cmd = ["swift","test","--jobs","3","--filter","ProposalReplay"]
        if args.disable_sandbox: cmd.append("--disable-sandbox")
        proc = subprocess.run(cmd,cwd=work,env={**os.environ,"DOT_PROPOSAL_INPUT":str(path)},capture_output=True,text=True,timeout=240)
        print(proc.stdout)
        if proc.returncode:
            print(proc.stderr)
            raise SystemExit(proc.returncode)
        rows = [json.loads(l.removeprefix("PROPOSAL_REPLAY ")) for l in proc.stdout.splitlines() if l.startswith("PROPOSAL_REPLAY ")]
        assert [r["i"] for r in rows] == list(range(len(cases)))
        metrics = {"model":score(cases,proposals)}
        for key in ("ranked","strict","full","agreement"):
            predictions = [r[key] if key!="ranked" or not r["ambiguous"] else [] for r in rows]
            metrics[key] = score(cases,predictions)
        args.output.write_text(json.dumps({"fixture_sha256":result["fixture_sha256"],"proposal_sha256":hashlib.sha256(result_path.read_bytes()).hexdigest(),"metrics":metrics,"predictions":rows},indent=2)+"\n")
        print(json.dumps(metrics,indent=2))
if __name__ == "__main__":
    main()
