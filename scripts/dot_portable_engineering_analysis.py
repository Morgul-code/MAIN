#!/usr/bin/env python3
"""Offline Swift tests of exact analysis/read/patch source, mock loopback transport.
LocalProvider's pinned model enum, Failure/Transport and strict-object parser
are extracted exactly; HTTP is a deliberate no-network stub. No real LLM.
"""
from pathlib import Path
import shutil, subprocess, sys, tempfile
ROOT=Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix='main-engineering-analysis-') as name:
    work=Path(name)
    (work/'core').mkdir(); (work/'tests').mkdir()
    core=ROOT/'app/Sources/MainCore'
    for file in ("EngineeringReadPolicy.swift", "EngineeringCreatePolicy.swift", "EngineeringReadSession.swift", "EngineeringFileChecks.swift", "EngineeringPatchPolicy.swift",
                 "EngineeringAnalysisPolicy.swift", "EngineeringLocalReviewer.swift", "EngineeringAdvisoryWorkflow.swift"):
        shutil.copyfile(core/file,work/'core'/file)
    for file in ("EngineeringInspectorFixture.swift", "EngineeringFileChecksTests.swift", "EngineeringReadPolicyTests.swift", "EngineeringReadNativeTests.swift",
                 "EngineeringPatchPolicyTests.swift", "EngineeringPatchSessionTests.swift", "EngineeringPatchHandoffTests.swift", "EngineeringAnalysisTests.swift", "EngineeringAdvisoryWorkflowTests.swift"):
        shutil.copyfile(ROOT/'app/Tests/MainCoreTests'/file,work/'tests'/file)
    source=(core/'LocalProvider.swift').read_text()
    origin=source[source.index('    static let origin ='):source.index('    static let digest =')]
    models=source[source.index('    package enum Model:'):source.index('    package private(set) var model')]
    # Future integrated LocalProvider may have telemetry before its selection.
    models=models.split('    package let telemetry')[0]
    (work/'core/LocalPinnedContract.swift').write_text('import Foundation\npackage enum LocalProvider {\n'+origin+models+'}\n')
    source=(core/'Dialogue.swift').read_text()
    (work/'core/Failure.swift').write_text('import Foundation\n'+source[source.index('package enum Failure:'):source.index('package struct Turn:')])
    source=(core/'Transport.swift').read_text()
    (work/'core/Transport.swift').write_text('import Foundation\nimport FoundationNetworking\n'+
        source[source.index('struct Reply'):source.index('private final class NoRedirect:')]+'''
@MainActor final class HTTP: Transport {
    init(local: Bool) {}
    func fetch(_ request: URLRequest) async throws -> Reply { throw Failure.denied }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws { throw Failure.denied }
}
''')
    source=(core/'AgentLoop.swift').read_text()
    (work/'core/Parser.swift').write_text('import Foundation\nenum AgentLoopContract {\n'+
        source[source.index('    static func strictObject('):source.index('    package static let instructions', source.index('    static func strictObject('))]+'}\n')
    (work/'Package.swift').write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name:"PortableEngineeringAnalysis", targets:[.target(name:"MainCore",path:"core"),
 .testTarget(name:"AnalysisTests",dependencies:["MainCore"],path:"tests")])
''')
    subprocess.run(['swift','test','--jobs','2',*sys.argv[1:]],cwd=work,check=True)
