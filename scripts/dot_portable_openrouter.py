#!/usr/bin/env python3
"""Offline Swift tests of exact OpenRouter provider, wire format, proposal parser.
Production transport is replaced by a no-network stub. Not native macOS acceptance.
"""
from pathlib import Path
import shutil, subprocess, sys, tempfile
ROOT=Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix='main-openrouter-') as name:
    work=Path(name)
    (work/'core').mkdir(); (work/'tests').mkdir()
    shutil.copyfile(ROOT/'app/Sources/MainCore/OpenRouterProvider.swift',work/'core/OpenRouterProvider.swift')
    shutil.copyfile(ROOT/'app/Tests/MainCoreTests/OpenRouterProviderTests.swift',work/'tests/OpenRouterProviderTests.swift')
    shutil.copyfile(ROOT/'app/Tests/MainCoreTests/ModelBudgetRoutingTests.swift',work/'tests/ModelBudgetRoutingTests.swift')
    shutil.copyfile(ROOT/'app/Tests/MainCoreTests/ModelModuleBudgetTests.swift',work/'tests/ModelModuleBudgetTests.swift')
    for file in ('ModelRouting','ModelBudgetLedger','ModelBudgetAuthority','OpenRouterContextPlanner'):
        shutil.copyfile(ROOT/f'app/Sources/MainCore/{file}.swift',work/f'core/{file}.swift')
    source=(ROOT/'app/Sources/MainCore/Dialogue.swift').read_text()
    contracts=source[source.index('package enum Mode:'):source.index('package struct Exchange:')]
    if 'case openrouter' not in contracts:
        contracts=contracts.replace('case gemini = "Gemini"','case gemini = "Gemini"\n    case openrouter = "OpenRouter"')
    (work/'core/DialogueContracts.swift').write_text('import Foundation\n' + contracts +
        source[source.index('package struct Capabilities:'):source.index('    static func localInstructions')] +
        """}
package struct ActionRequest {}
package struct Attachment: Equatable, Sendable {}
""")
    shutil.copyfile(ROOT/'app/Tests/MainCoreTests/TransportBoundsTests.swift',work/'tests/TransportBoundsTests.swift')
    source=(ROOT/'app/Sources/MainCore/Transport.swift').read_text()
    (work/'core/Transport.swift').write_text('import Foundation\nimport FoundationNetworking\n' +
        source[source.index('struct Reply'):source.index('private final class NoRedirect:')] +
        """@MainActor final class HTTP: Transport {
    func fetch(_ request: URLRequest) async throws -> Reply { throw Failure.denied }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws { throw Failure.denied }
}
""")
    source=(ROOT/'app/Sources/MainCore/AgentLoop.swift').read_text()
    (work/'core/Parser.swift').write_text('import Foundation\nenum AgentLoopContract {\n' +
        source[source.index('    static func strictObject('):source.index('    package static let instructions', source.index('    static func strictObject('))]+'}\n')
    (work/'Package.swift').write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name:"PortableOpenRouter", targets:[.target(name:"MainCore",path:"core"),
 .testTarget(name:"RouterTests",dependencies:["MainCore"],path:"tests")])
''')
    subprocess.run(['swift','test','--jobs','2',*sys.argv[1:]],cwd=work,check=True)
