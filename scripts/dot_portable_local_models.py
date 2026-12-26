#!/usr/bin/env python3
"""Exercise actual pinned model selection/requests with fake loopback transport.
No network, no model download, no real inference or hardware benchmark.
"""
from pathlib import Path
import tempfile, shutil, subprocess, sys
from portable_retrieval import prepare, CORE, TESTS, between
ROOT=CORE.parents[2]
with tempfile.TemporaryDirectory(prefix="main-local-selection-") as name:
    work = Path(name)
    prepare(work)
    support = work / "core" / "Support.swift"
    text = support.read_text()
    support.write_text("import Foundation\nimport MainDomain\n" + text[text.index("package enum Intent {"):])
    dialogue=(CORE/"Dialogue.swift").read_text()
    (work/"core"/"LocalContracts.swift").write_text(
        "import Foundation\nimport MainDomain\n" +
        between(dialogue,"package enum Mode:", "package struct Exchange:") +
        between(dialogue,"package struct Capabilities:", "@MainActor package final class MockProvider:") +
        "\npackage struct Attachment: Equatable, Sendable {}\n")
    for n in ("LocalProvider","ActionRequest","AgentMissionModelContract","AgentMemoryTool", "AgentLoop", "ReceiptGuard"):
        s=(CORE/(n+".swift")).read_text()
        (work/"core"/(n+".swift")).write_text("import FoundationNetworking\n"+s)
    # The candidate schema is independent of model routing; test structured
    # actions using the exact ActionRequest schema.
    (work/"core"/"CandidateStub.swift").write_text(
        'package enum CandidateReader { static let instructions=""; static func schema(for: String) -> [String:any Sendable] { [:] } }')
    transport=(CORE/"Transport.swift").read_text()
    (work/"core"/"LocalTransport.swift").write_text("import Foundation\nimport FoundationNetworking\n" +
        between(transport,"struct Reply", "private final class NoRedirect:") +
        """
@MainActor final class HTTP: Transport {
    init(local: Bool) {}
    func fetch(_ request: URLRequest) async throws -> Reply { throw Failure.denied }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws { throw Failure.denied }
}
""")
    shutil.copyfile(TESTS/"LocalModelSelectionTests.swift",work/"tests"/"LocalModelSelectionTests.swift")
    subprocess.run(["swift","test","--jobs","3","--filter","LocalModelSelectionTests",*sys.argv[1:]],cwd=work,check=True)
