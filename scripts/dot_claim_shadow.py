#!/usr/bin/env python3
"""Experimental claim-view diagnostic on existing opened synthetic corpora.
The Swift diagnostic receives facts and query strings only. Expected labels are
scored afterward; unsupported requests are not counted as correct empty.
Never calls a model or the production dialogue, and never opens personal data.
"""
from pathlib import Path
import hashlib
import json
import subprocess
import sys
import tempfile
from portable_retrieval import prepare, ROOT

CORPORA = ('M3.3_MEMORY_BLIND.json','DOT_M33_FIRST_PERSON_HOLDOUT.json',
           'DOT_M33_SECOND_HOLDOUT.json','DOT_M33_THIRD_HOLDOUT.json')
SWIFT = '''import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct ClaimShadowDiagnostic {
    struct Corpus: Decodable { let name: String; let facts, questions: [String] }
    @Test func shadow() throws {
        let path = try #require(ProcessInfo.processInfo.environment["DOT_CLAIM_QUERIES"])
        let corpora = try JSONDecoder().decode([Corpus].self, from: Data(contentsOf: URL(fileURLWithPath:path)))
        for c in corpora {
            let f = Examples(); let rows = try f.snapshot(c.facts.map { Draft($0) }).records
            let index = SourceClaimIndex(records: rows, now:f.now)
            let rowIDs = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.element.id, $0.offset) })
            var results: [[String:Any]] = []
            for (i,q) in c.questions.enumerated() {
                let status: String; let claims: [SourceClaimIndex.Claim]
                switch index.examine(q) {
                case .unsupported: status="unsupported"; claims=[]
                case .absent: status="absent"; claims=[]
                case .conflict(let c): status="conflict"; claims=c
                case .proof(let c): status="proof"; claims=c
                }
                results.append(["i":i,"status":status,"ids":Array(Set(claims.compactMap { rowIDs[$0.recordID] })).sorted()])
            }
            let report: [String:Any] = ["name":c.name,"claims":index.claims.count,"predictions":results]
            print("CLAIM_SHADOW " + String(decoding: try JSONSerialization.data(withJSONObject:report, options:[.sortedKeys]),as:UTF8.self))
        }
    }
}
'''

def main():
    import os
    if sys.argv[1:] not in ([], ['--disable-sandbox']):
        sys.exit(__doc__)
    sources={name:json.loads((ROOT/'docs'/name).read_text()) for name in CORPORA}
    query_only=[dict(name=name, facts=d['facts'],questions=[r['q'] for r in d['cases']]) for name,d in sources.items()]
    with tempfile.TemporaryDirectory(prefix='main-claim-shadow-') as name:
        work=Path(name); prepare(work)
        (work/'tests/ClaimShadowDiagnostic.swift').write_text(SWIFT)
        path=work/'query_only.json';path.write_text(json.dumps(query_only,ensure_ascii=False))
        run=subprocess.run(['swift','test','--jobs','3',*sys.argv[1:],'--filter','ClaimShadowDiagnostic'],cwd=work,
            env={**os.environ,'DOT_CLAIM_QUERIES':str(path)}, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,text=True,check=True)
        observed=[json.loads(line.split('CLAIM_SHADOW ',1)[1]) for line in run.stdout.splitlines() if line.startswith('CLAIM_SHADOW ')]
    assert {r['name'] for r in observed}==set(CORPORA)
    for r in observed:
        name=r['name'];labels=sources[name]['cases']; predictions=r['predictions']
        assert len(labels)==len(predictions) and [p['i'] for p in predictions]==list(range(len(labels)))
        counts={status:sum(p['status']==status for p in predictions) for status in ('unsupported','absent','conflict','proof')}
        true=false=exact=correct_empty=0
        for label,p in zip(labels,predictions):
            wanted=set(label['ids']);actual=set(p['ids'])
            if p['status']=='proof':
                true+=len(wanted&actual);false+=len(actual-wanted);exact+=int(wanted==actual)
            if p['status']=='absent' and not wanted:correct_empty+=1
        r['metrics']={**counts,'n':len(labels),'trueProofRows':true,'falseProofRows':false,'exactProofCases':exact,
            'correctExplicitEmpty':correct_empty,'totalRelevant':sum(len(l['ids']) for l in labels),
            'corpus_sha256':hashlib.sha256((ROOT/'docs'/name).read_bytes()).hexdigest()}
        print(name,r['metrics'],file=sys.stderr)
    print(json.dumps({'mode':'opened local-only claim shadow (not production or independent gate)','corpora':observed},ensure_ascii=False,indent=2))

if __name__=='__main__':main()
