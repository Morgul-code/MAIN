#!/usr/bin/env python3
"""Synthetic offline test of exact Workspace budget persistence methods and lock.
A minimal JSON codec substitutes for native authenticated storage; native
ModelBudgetWorkspaceTests exercise the actual encrypted Workspace on macOS.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="main-budget-replica-") as name:
    work = Path(name)
    for folder in ("domain", "core", "tests"):
        (work / folder).mkdir()
    domain = (ROOT / "engine/Domain.swift").read_text()
    wire = (ROOT / "engine/Wire.swift").read_text()
    (work / "domain/Domain.swift").write_text(
        "import Foundation\n#if canImport(Darwin)\nimport Darwin\n#else\nimport Glibc\n#endif\n"
        + domain[domain.index("package enum DomainError:"):domain.index("package enum MemoryCategory:")]
        + wire[wire.index("package enum ProtectedFiles"):wire.index("package enum Packet")]
    )
    for file in ("WorkspaceReplicaGate", "ModelBudgetAuthority", "ModelBudgetLedger", "ModelRouting", "ModelUsageTelemetry"):
        shutil.copyfile(ROOT / f"app/Sources/MainCore/{file}.swift", work / f"core/{file}.swift")
    source = (ROOT / "app/Sources/MainCore/Workspace.swift").read_text()
    methods = source[source.index("    private func persist(_ candidate: Replica"):source.index("    /// Must be called after explicit Keychain save/load")]
    (work / "core/Workspace.swift").write_text(
        """import Foundation
import MainDomain
private struct Snapshot: Codable { let owner: UUID }
private struct Replica: Codable {
    var format = 1
    var canonical: Snapshot
    var personal: Snapshot
    var preferred = Mode.cloud.rawValue
    var modelBudgetState: ModelBudgetState?
    var manualDeadlineTaskLinks: [UUID: UUID]?
}
private struct Cipher {
    init() {}
    init(_ fixture: Data, label: String) {} // test shim, deliberately not encryption
    func seal<T: Encodable>(_ value: T, context: String) throws -> Data {
        try JSONEncoder().encode(value)
    }
    func open<T: Decodable>(_ type: T.Type, _ data: Data, context: String) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }
}
package enum Mode: String { case local, cloud }
package struct ProfileKeys { let owner = UUID(); func scoped(_ name: String) -> Data { Data(name.utf8) } }
@MainActor protocol ServerConnection: Sendable { }
@MainActor package final class Workspace: ModelBudgetAuthority {
    private let keys: ProfileKeys
    private let cache: URL
    private let cipher = Cipher()
    private var replica: Replica
    private var persistedReplicaData: Data?
    private var dialogueObservationEpoch = UUID() // unrelated volatile archive UI invalidation
    private let busy = false
    private let networked = false
    package let navigationIdentity = UUID()
    private let approval: Int? = nil
    package var preferred: Mode { Mode(rawValue: replica.preferred)! }
    init(directory: URL, keys: ProfileKeys, server: any ServerConnection) throws {
        self.keys = keys
        cache = directory.appendingPathComponent("replica.sealed")
        let snapshot = try WorkspaceReplicaGate.locked(directory: directory) {
            try WorkspaceReplicaGate.read(directory.appendingPathComponent("replica.sealed"))
        }
        persistedReplicaData = snapshot
        if let snapshot {
            replica = try cipher.open(Replica.self, snapshot, context: keys.owner.uuidString)
        } else {
            replica = Replica(canonical: Snapshot(owner: keys.owner), personal: Snapshot(owner: keys.owner))
        }
    }
""" + methods + "}\n"
    )
    test = (ROOT / "app/Tests/MainCoreTests/ModelBudgetWorkspaceTests.swift").read_text()
    # Omit only the original encrypted-byte assertion unavailable in this JSON shim.
    test = test.replace(
        "private actor BudgetOfflineServer: ServerConnection {\n"
        "    func configure(_ grants: Grants) {}\n"
        "    func disconnect() {}\n"
        "    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }\n}",
        "@MainActor private final class BudgetOfflineServer: ServerConnection {}"
    )
    test = test.replace(
        '        let sealed = try Data(contentsOf: root.appendingPathComponent("replica.sealed"))\n'
        '        #expect(!String(decoding: sealed, as: UTF8.self).contains("modelBudgetState"))\n', ""
    )
    # The explicitly native legacy encrypted-replica migration test uses
    # Cipher/ProtectedFiles directly. Keep it in the native suite, not this
    # deliberately plaintext concurrency shim.
    fixtures = test.find("private struct LegacyBudgetReplicaFixture:")
    if fixtures >= 0:
        test = test[:fixtures] + test[test.index("@MainActor struct ModelBudgetWorkspaceTests", fixtures):]
    start = test.find("    @Test func oldSealedReplicaMigratesAndModulePoliciesSurviveNewSealedRestart()")
    if start >= 0:
        end = test.find("    @Test func ", start + 1)
        if end < 0:
            raise RuntimeError("expected another native budget test after migration fixture")
        test = test[:start] + test[end:]
    (work / "tests/WorkspaceBudgetTests.swift").write_text(test)
    passive = (ROOT / "app/Tests/MainCoreTests/PassiveUsageWorkspaceTests.swift").read_text()
    passive = passive.replace(
        "private actor PassiveUsageOfflineServer: ServerConnection {\n"
        "    func configure(_ grants: Grants) {}\n"
        "    func disconnect() {}\n"
        "    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }\n}",
        "@MainActor private final class PassiveUsageOfflineServer: ServerConnection {}"
    )
    passive = passive.replace('        #expect(!String(decoding: sealed, as: UTF8.self).contains("gemini"))\n', "")
    (work / "tests/PassiveUsageWorkspaceTests.swift").write_text(passive)
    (work / "Package.swift").write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name:"PortableReplicaBudget", targets:[
 .target(name:"MainDomain",path:"domain"),
 .target(name:"MainCore",dependencies:["MainDomain"],path:"core"),
 .testTarget(name:"BudgetTests",dependencies:["MainCore","MainDomain"],path:"tests")])
''')
    subprocess.run(["swift", "test", "--jobs", "2", *sys.argv[1:]], cwd=work, check=True)
