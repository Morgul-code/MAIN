#!/usr/bin/env python3
"""Synthetic Linux hybrid diagnostic with real local model. Not native acceptance.

Requires the verified pinned local model and Ollama 0.40.25 serving only 127.0.0.1:11438.
Uses candidate Swift ranking, context and MemorySearch implementation; scalar dot
and loopback HTTP adapters replace Accelerate and native streaming transport.
"""
from pathlib import Path
import shutil
import argparse
import subprocess
import tempfile
import os
import json
from portable_retrieval import prepare, between, ROOT, CORE, TESTS
from dot_score_retrieval import score
from dot_review_dataset import read_dataset, query_only, review_result

PINNED_RUNTIME = "0.40.25"
PINNED_EMBED = "85462619ee721b466c5927d109d4cb765861907d5417b9109caebc4e614679f1"

def parse_args():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--disable-sandbox", action="store_true")
    p.add_argument("--trace-stages", action="store_true")
    p.add_argument("--recovery-tests", action="store_true")
    p.add_argument("--review-dataset", type=Path)
    p.add_argument("--candidate")
    p.add_argument("--sha256")
    p.add_argument("--output", type=Path)
    p.add_argument("--validate-only", action="store_true")
    a = p.parse_args()
    if a.review_dataset:
        if a.trace_stages or a.recovery_tests or not a.candidate or not a.sha256 or (not a.validate_only and not a.output):
            p.error("review requires candidate, SHA, and output (or validate-only); no trace or recovery mode")
    elif a.candidate or a.sha256 or a.output or a.validate_only:
        p.error("review arguments require --review-dataset")
    return a

def private_review(args):
    if args.review_dataset is None:
        return None
    os.umask(0o077)
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    if head != args.candidate or subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT, text=True).strip():
        raise RuntimeError("review requires clean checkout of exact frozen candidate")
    if args.review_dataset.resolve().is_relative_to(ROOT.resolve()):
        raise RuntimeError("review dataset belongs outside the repository")
    if args.output and (args.output.resolve().exists() or args.output.resolve().is_relative_to(ROOT.resolve())):
        raise RuntimeError("choose a new output file outside the repository")
    return read_dataset(args.review_dataset, args.sha256, args.candidate)


def main():
    opts = parse_args()
    review = private_review(opts)
    if opts.validate_only:
        print("PORTABLE_REVIEW_SCHEMA_OK", opts.sha256, "facts", len(review["facts"]), "cases", len(review["cases"]))
        return
    if review is not None:
        # Only the existing isolated local pinned runtime; never ask a remote
        # model or service for independent review. This is not a native gate.
        from dot_compact_verifier import request
        if request("version")["version"] != PINNED_RUNTIME:
            raise RuntimeError("wrong local runtime")
        tags = [m for m in request("tags")["models"] if m["name"] == "embeddinggemma:300m"]
        if len(tags) != 1 or tags[0]["digest"] != PINNED_EMBED:
            raise RuntimeError("wrong embedding manifest")
    swift_options = ["--disable-sandbox"] if opts.disable_sandbox else []
    with tempfile.TemporaryDirectory(prefix='main-hybrid-portable-') as name:
        work = Path(name)
        prepare(work)
        stage_trace = opts.trace_stages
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
        if opts.recovery_tests:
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
                    *swift_options]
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
        datasets = ['private-review'] if review is not None else os.environ.get('DOT_CORPORA', ','.join(allowed[:2])).split(',')
        if review is None and (not datasets or any(x not in allowed for x in datasets)):
            raise ValueError('only known synthetic corpora permitted')
        for dataset in datasets:
            corpus = review if review is not None else json.loads((ROOT/'docs'/dataset).read_text())
            query_path = work / 'query-input.json'
            query_path.write_text(json.dumps(query_only(corpus), ensure_ascii=False))
            query_path.chmod(0o600)
            env = dict(os.environ, MAIN_DOT_HYBRID='1', DOT_DATASET=str(query_path), NO_PROXY='127.0.0.1,localhost')
            # This adapter deliberately excludes cloud authorization/provider
            # routes; it must not claim unrelated native tests pass.
            args = ['swift','test','--jobs','3','--filter','DotFirstPersonHybridTests',*swift_options]
            try:
                result = subprocess.run(args,cwd=work,env=env,stdout=subprocess.PIPE,
                                        stderr=subprocess.STDOUT,text=True,timeout=1800 if review is not None else (600 if stage_trace else 360))
            except subprocess.TimeoutExpired as e:
                partial = e.stdout or b''
                if review is None:
                    print(partial.decode(errors='replace') if isinstance(partial, bytes) else partial, flush=True)
                raise RuntimeError(f'{dataset} incomplete: timeout; no final score') from e
            if review is None:
                print(result.stdout,flush=True)
            if result.returncode:
                raise RuntimeError(f'{dataset} incomplete: {result.returncode}')
            if review is not None:
                scored = review_result(corpus,result.stdout,candidate=opts.candidate,corpus_sha=opts.sha256,
                                       model=PINNED_EMBED,smoke=True)
                scored.update(mode='portable-review-preflight',runtime=PINNED_RUNTIME,native_acceptance=False,gate_passed=False)
                with opts.output.resolve().open('x') as out:
                    json.dump(scored,out,ensure_ascii=False,indent=2)
                print('PORTABLE_REVIEW_METRICS',json.dumps(scored['metrics'],ensure_ascii=False),flush=True)
                return
            summary = score(corpus,result.stdout,'DOTRETRIEVE')
            print('PORTABLE_HYBRID',dataset,json.dumps(summary,ensure_ascii=False),flush=True)
            if stage_trace:
                print('PORTABLE_STAGES', dataset,
                      json.dumps(stage_report(corpus,result.stdout),
                                 ensure_ascii=False), flush=True)


if __name__ == '__main__':
    main()
