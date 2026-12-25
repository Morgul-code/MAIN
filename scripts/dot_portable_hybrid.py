#!/usr/bin/env python3
"""Synthetic Linux hybrid diagnostic with real local model. Not native acceptance.

Requires the verified pinned local model and Ollama 0.40.25 serving only 127.0.0.1:11438.
Uses candidate Swift ranking, context and MemorySearch implementation; scalar dot
and loopback HTTP adapters replace Accelerate and native streaming transport.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import os
import json
from portable_retrieval import prepare, between, ROOT, CORE, TESTS
from dot_score_retrieval import score


def main():
    with tempfile.TemporaryDirectory(prefix='main-hybrid-portable-') as name:
        work = Path(name)
        prepare(work)
        stage_trace = '--trace-stages' in sys.argv
        if stage_trace:
            from dot_stage_trace import instrument_ranker, stage_report
            ranker = work/'core/MemoryRanker.swift'
            ranker.write_text(instrument_ranker(ranker.read_text()))
        (work/'tests/Diagnostics.swift').unlink()
        (work/'tests/Inflection.swift').unlink()
        shutil.copyfile(TESTS/'EvidenceSufficiencyTests.swift', work/'tests/EvidenceSufficiencyTests.swift')
        context = (CORE/'PersonalContext.swift').read_text()
        context = context.replace(between(context, '    @MainActor func permits', '    private static let riskyInstruction'), '')
        # Other providers never run in this adapter. Preserve exact local-mode guard.
        context = context.replace('mode != .cloud || !Conversation.blocksRemote(question),', 'mode != .cloud,')
        (work/'core/PersonalContext.swift').write_text(context)
        dialogue = (CORE/'Dialogue.swift').read_text()
        with (work/'core/Support.swift').open('a') as f:
            f.write('\nenum Dialogue {\n'+between(dialogue, '    nonisolated package static func statusQuery', '    @discardableResult package func send').replace('nonisolated package static', 'static')+'}\n')
        memory = (CORE/'MemorySearch.swift').read_text().replace('import Accelerate','import FoundationNetworking')
        (work/'core/MemorySearch.swift').write_text(memory)
        (work/'core/PortableHTTP.swift').write_text('''import Foundation
import FoundationNetworking
import MainDomain

enum vDSP {
    static func dot(_ a: [Float], _ b: [Float]) -> Float { zip(a,b).reduce(0) { $0 + $1.0 * $1.1 } }
}
enum Failure: Error { case localMissing, provider }
enum LocalProvider { static let origin = "http://127.0.0.1:11438" }
struct Reply {
    let status: Int
    let body: Data
    var code: String? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        return (json["error"] as? [String: Any])?["code"] as? String ?? json["error"] as? String
    }
    func checked() throws -> Data { guard status == 200 else { throw Failure.provider }; return body }
}
@MainActor protocol Transport { func fetch(_ request: URLRequest) async throws -> Reply }
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
@MainActor final class HTTP: Transport {
    let session: URLSession
    init(local: Bool) {
        precondition(local)
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil; c.httpCookieStorage = nil; c.urlCredentialStorage = nil; c.httpShouldSetCookies = false
        c.connectionProxyDictionary = [:]
        session = URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }
    func fetch(_ request: URLRequest) async throws -> Reply {
        guard request.url?.absoluteString.hasPrefix(LocalProvider.origin + "/api/") == true else { throw Failure.provider }
        let (body, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, body.count < 8_000_000 else { throw Failure.provider }
        return Reply(status: http.statusCode, body: body)
    }
}
''')
        if '--recovery-tests' in sys.argv:
            # Exercise the production MemorySearch with scripted transport
            # responses; no server or model required. Native authorization
            # and network transport still need the macOS tests.
            stub = between((TESTS/'Simulators.swift').read_text(),
                           '@MainActor final class StubHTTP:', '    func discovery()')
            stub = stub[:stub.index('    func lines(')]
            (work/'tests/StubHTTP.swift').write_text(
                'import Foundation\nimport FoundationNetworking\n@testable import MainCore\n'+stub+'}\n')
            recovery = (TESTS/'DotEmbeddingRecoveryTests.swift').read_text()
            (work/'tests/DotEmbeddingRecoveryTests.swift').write_text(
                recovery.replace('import Foundation', 'import Foundation\nimport FoundationNetworking'))
            args = ['swift','test','--jobs','3','--filter','DotEmbeddingRecoveryTests',
                    *[a for a in sys.argv[1:] if a != '--recovery-tests']]
            subprocess.run(args,cwd=work,check=True)
            return
        # Native holdout test body, only replace path and fixture environment; no labels passed to ranking.
        test = (TESTS/'DotFirstPersonHybridTests.swift').read_text()
        test = test.replace(between(test, '        var root = URL(fileURLWithPath:', '        let f = Examples()'),
                            '        let path = try #require(ProcessInfo.processInfo.environment["DOT_DATASET"])\n'
                            '        let data = try JSONDecoder().decode(Input.self, from: Data(contentsOf: URL(fileURLWithPath: path)))\n')
        if stage_trace:
            # Trace indices are meaningful only when permission filtering
            # leaves the entire synthetic fixture in its original order, or
            # excludes it altogether. Do not silently misattribute a row.
            marker = 'try #require(search.usedVectors && search.indexed == allowed.count)'
            assert marker in test
            test = test.replace(marker, marker + '\n                try #require(allowed.map { $0.0.id } == rows.map(\\.id))')
        (work/'tests/Hybrid.swift').write_text(test)
        allowed = ('M3.3_MEMORY_BLIND.json', 'DOT_M33_FIRST_PERSON_HOLDOUT.json', 'DOT_M33_SECOND_HOLDOUT.json', 'DOT_M33_THIRD_HOLDOUT.json')
        datasets = os.environ.get('DOT_CORPORA', ','.join(allowed[:2])).split(',')
        if not datasets or any(x not in allowed for x in datasets):
            raise ValueError('only known synthetic corpora permitted')
        for dataset in datasets:
            from dot_review_dataset import query_only
            corpus = json.loads((ROOT/'docs'/dataset).read_text())
            query_path = work / 'query-input.json'
            query_path.write_text(json.dumps(query_only(corpus), ensure_ascii=False))
            env = dict(os.environ, MAIN_DOT_HYBRID='1', DOT_DATASET=str(query_path), NO_PROXY='127.0.0.1,localhost')
            # This adapter deliberately excludes cloud authorization/provider
            # routes; it must not claim unrelated native tests pass.
            args = ['swift','test','--jobs','3','--filter','DotFirstPersonHybridTests',*[a for a in sys.argv[1:] if a != '--trace-stages']]
            try:
                result = subprocess.run(args,cwd=work,env=env,stdout=subprocess.PIPE,
                                        stderr=subprocess.STDOUT,text=True,timeout=600 if stage_trace else 360)
            except subprocess.TimeoutExpired as e:
                partial = e.stdout or b''
                print(partial.decode(errors='replace') if isinstance(partial, bytes) else partial, flush=True)
                raise RuntimeError(f'{dataset} incomplete: timeout; no final score') from e
            print(result.stdout,flush=True)
            if result.returncode:
                raise RuntimeError(f'{dataset} incomplete: {result.returncode}')
            summary = score(corpus,result.stdout,'DOTRETRIEVE')
            print('PORTABLE_HYBRID',dataset,json.dumps(summary,ensure_ascii=False),flush=True)
            if stage_trace:
                print('PORTABLE_STAGES', dataset,
                      json.dumps(stage_report(corpus,result.stdout),
                                 ensure_ascii=False), flush=True)


if __name__ == '__main__':
    main()
