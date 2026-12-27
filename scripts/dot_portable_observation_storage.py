#!/usr/bin/env python3
"""Offline file-lock/CAS tests of production observation persistence.
A synthetic envelope substitutes for native authenticated encryption; native
macOS tests exercise CryptoKit. No credentials, real account, or network.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="main-observation-files-") as name:
    work = Path(name)
    for folder in ("domain", "core", "tests"):
        (work / folder).mkdir()
    domain = (ROOT / "engine/Domain.swift").read_text()
    wire = (ROOT / "engine/Wire.swift").read_text()
    (work / "domain/Domain.swift").write_text(
        "import Foundation\n#if canImport(Darwin)\nimport Darwin\n#else\nimport Glibc\n#endif\n"
        + domain[domain.index("package enum DomainError:"):domain.index("package enum MemoryCategory:")]
        + wire[wire.index("package enum ProtectedFiles"):wire.index("package enum Packet")]
        + """
package struct ProfileKeys: Sendable {
    package let owner = UUID()
    package init() {}
    package func scoped(_ name: String) -> Data { Data((owner.uuidString + name).utf8) }
}
package struct Cipher: Sendable {
    private let marker: Data
    package init(_ marker: Data, label: String) { self.marker = marker + Data(label.utf8) }
    // TEST SHIM, NOT ENCRYPTION. Marker checks simulate wrong-key and
    // malformed-envelope failure; real cryptographic tests run on macOS.
    package func seal<T: Encodable>(_ value: T, context: String) throws -> Data {
        marker + Data(context.utf8) + (try JSONEncoder().encode(value))
    }
    package func open<T: Decodable>(_ type: T.Type, _ data: Data, context: String) throws -> T {
        let prefix = marker + Data(context.utf8)
        guard data.starts(with: prefix) else { throw DomainError.damaged }
        return try JSONDecoder().decode(type, from: Data(data.dropFirst(prefix.count)))
    }
}
"""
    )
    for file in ("ObservationEngine", "EncryptedObservationStorage", "WorkspaceReplicaGate", "ManualWorkActivity"):
        shutil.copyfile(ROOT / f"app/Sources/MainCore/{file}.swift", work / f"core/{file}.swift")
    test = (ROOT / "app/Tests/MainCoreTests/ObservationNativeStorageTests.swift").read_text()
    # Projection test requires unrelated service/domain modules. It remains in native tests.
    test = test[:test.index("    @Test func pureProjections")] + "}\n"
    (work / "tests/ObservationNativeStorageTests.swift").write_text(test)
    (work / "Package.swift").write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name:"PortableObservationStorage", targets:[
 .target(name:"MainDomain",path:"domain"),
 .target(name:"MainCore",dependencies:["MainDomain"],path:"core"),
 .testTarget(name:"ObservationTests",dependencies:["MainCore","MainDomain"],path:"tests")])
''')
    subprocess.run(["swift", "test", "--jobs", "2", *sys.argv[1:]], cwd=work, check=True)
