#!/usr/bin/env python3
"""Offline Linux dialogue regression, not native macOS/security acceptance.

Uses production Dialogue, History, LocalProvider stream, PersonalContext and
MemorySearch with scripted HTTP. The cloud/provider-candidate paths are
excluded; real HTTP is deliberately unavailable. No account or model.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from portable_retrieval import prepare, between, CORE, TESTS

def main():
    if sys.argv[1:] not in ([], ['--disable-sandbox']):
        sys.exit(__doc__)
    with tempfile.TemporaryDirectory(prefix='main-dialogue-portable-') as name:
        work = Path(name)
        prepare(work)
        # Native-only fixtures are replaced by the synthetic portable fixtures.
        for path in (work/'tests').glob('*.swift'):
            if path.name != 'Examples.swift': path.unlink()
        dialogue = (CORE/'Dialogue.swift').read_text()
        support = (work/'core/Support.swift').read_text()
        support = support.replace(between(dialogue, 'package enum Mode:', 'package enum Failure:'), '')
        (work/'core/Support.swift').write_text(support)
        (work/'core/Dialogue.swift').write_text('import MainDomain\n'+dialogue)
        for file in ('PersonalContext.swift', 'History.swift', 'ActionRequest.swift', 'ReceiptGuard.swift'):
            shutil.copyfile(CORE/file, work/'core'/file)
        provider = (CORE/'LocalProvider.swift').read_text()
        provider = provider.replace(between(provider, '    func candidate(', '    package func stream'), '')
        (work/'core/LocalProvider.swift').write_text('import FoundationNetworking\n'+provider)
        memory = (CORE/'MemorySearch.swift').read_text().replace('import Accelerate','import FoundationNetworking')
        (work/'core/MemorySearch.swift').write_text(memory)
        receipt = between((CORE/'Workspace.swift').read_text(), 'package enum Delivery:', 'package struct PendingWrite:')
        (work/'core/OfflineAdapters.swift').write_text('''import Foundation
import FoundationNetworking
import MainDomain
''' + receipt + '''
enum vDSP {
    static func dot(_ a: [Float], _ b: [Float]) -> Float { zip(a,b).reduce(0) { $0 + $1.0 * $1.1 } }
}
enum Conversation {
    static func blocksRemote(_ question: String) -> Bool { true }
}
@MainActor final class PlanProvider: AIProvider {
    var capabilities: Capabilities { .init(mode: .cloud, model: "", problem: .denied) }
    var audience: String? { nil }
    var sessionID: UUID? { nil }
    func stream(_ messages: [Turn], emit: @escaping Emit) async throws { throw Failure.denied }
}
struct Reply {
    let status: Int
    let body: Data
    var code: String? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        return (json["error"] as? [String: Any])?["code"] as? String ?? json["error"] as? String
    }
    func checked() throws -> Data { guard status == 200 else { throw Failure.provider }; return body }
}
@MainActor protocol Transport {
    func fetch(_ request: URLRequest) async throws -> Reply
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws
}
@MainActor final class HTTP: Transport {
    init(local: Bool) {}
    func fetch(_ request: URLRequest) async throws -> Reply { throw Failure.denied }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws { throw Failure.denied }
}
''')
        stub = between((TESTS/'Simulators.swift').read_text(), '@MainActor final class StubHTTP:', '    func discovery()')
        (work/'tests/StubHTTP.swift').write_text('''import Foundation
import FoundationNetworking
@testable import MainCore
''' + stub + '''    func localCatalog(digest: String = LocalProvider.digest) throws {
        try enqueue(["models": [["name": LocalProvider.tag, "digest": digest]]])
    }
}
''')
        shutil.copyfile(TESTS/'DotCompoundDialogueTests.swift', work/'tests/DotCompoundDialogueTests.swift')
        subprocess.run(['swift','test','--jobs','3','--filter','DotCompoundDialogueTests',*sys.argv[1:]], cwd=work, check=True)

if __name__ == '__main__':
    main()
