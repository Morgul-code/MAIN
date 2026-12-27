#!/usr/bin/env python3
"""Compile exact GeminiProbe.swift and its mock-only tests on portable Swift.
No network, secrets, Keychain or UI. Native Transport and Keychain need macOS CI.
"""
from pathlib import Path
import shutil, subprocess, sys, tempfile
ROOT=Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix='main-gemini-probe-') as name:
    work=Path(name)
    (work/'core').mkdir(); (work/'tests').mkdir()
    for name in ('GeminiProbe', 'ActionRequest', 'AgentMissionModelContract', 'ModelRouting', 'ModelBudgetLedger', 'ModelUsageTelemetry'):
        shutil.copyfile(ROOT/'app/Sources/MainCore'/(name+'.swift'),work/'core'/(name+'.swift'))
    shutil.copyfile(ROOT/'app/Tests/MainCoreTests/GeminiProbeTests.swift',work/'tests/GeminiProbeTests.swift')
    shutil.copyfile(ROOT/'app/Tests/MainCoreTests/ModelUsageTelemetryTests.swift',work/'tests/ModelUsageTelemetryTests.swift')
    (work/'core/Transport.swift').write_text('''import Foundation
import FoundationNetworking
struct Reply { let status: Int; let body: Data }
@MainActor protocol Transport {
    func fetch(_ request: URLRequest) async throws -> Reply
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws
}
@MainActor final class HTTP: Transport {
    func fetch(_ request: URLRequest) async throws -> Reply { throw URLError(.unsupportedURL) }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws { throw URLError(.unsupportedURL) }
}
''')
    # Reuse actual provider protocol/value contracts and persona. Portable
    # routing stubs are intentionally insufficient for native privacy tests.
    source=(ROOT/'app/Sources/MainCore/Dialogue.swift').read_text()
    (work/'core/DialogueContracts.swift').write_text('import Foundation\n' +
        source[source.index('package enum Mode:'):source.index('package struct Exchange:')] +
        source[source.index('package struct Capabilities:'):source.index('    static func localInstructions')] +
        """}
package enum Conversation { static func blocksRemote(_ input: String) -> Bool { false } }
package enum Dialogue { static func statusQuery(_ input: String) -> Bool { false } }
package enum PersonalContext {
    static func exactQuery(_ input: String) -> String? { nil }
    static func candidateQuery(_ input: String) -> String? { nil }
    static func explicitRecall(_ input: String) -> Bool { false }
}
""")
    # Media import and resizing rely on macOS ImageIO/PDFKit. Only the
    # empty attachment path is exercised here; native AttachmentTests
    # validate real files, payloads and approval binding.
    (work/'core/Attachment.swift').write_text('''import Foundation
package struct Attachment: Equatable, Sendable {
    let image: Data? = nil
    let text: String? = nil
    static func check(_ files: [Self], for mode: Mode, question: String) -> String? { files.isEmpty ? nil : "unsupported portable fixture" }
}
''')
    (work/'Package.swift').write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name:"PortableGemini", targets:[.target(name:"MainCore",path:"core"),
 .testTarget(name:"ProbeTests",dependencies:["MainCore"],path:"tests")])
''')
    subprocess.run(['swift','test','--jobs','3',*sys.argv[1:]],cwd=work,check=True)
