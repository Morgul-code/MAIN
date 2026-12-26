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
    shutil.copyfile(ROOT/'app/Sources/MainCore/GeminiProbe.swift',work/'core/GeminiProbe.swift')
    shutil.copyfile(ROOT/'app/Tests/MainCoreTests/GeminiProbeTests.swift',work/'tests/GeminiProbeTests.swift')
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
    (work/'Package.swift').write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name:"PortableGemini", targets:[.target(name:"MainCore",path:"core"),
 .testTarget(name:"ProbeTests",dependencies:["MainCore"],path:"tests")])
''')
    subprocess.run(['swift','test','--jobs','3',*sys.argv[1:]],cwd=work,check=True)
