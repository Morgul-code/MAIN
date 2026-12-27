#!/usr/bin/env python3
"""Offline Swift tests of exact path/selection, POSIX inspector, and patch preview.
Linux tests use synthetic temp files; macOS security-scoped picker must be
checked on macOS, where the same native tests exercise Darwin no-follow IO.
"""
from pathlib import Path
import shutil, subprocess, sys, tempfile
ROOT=Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix='main-engineering-read-') as name:
    work=Path(name)
    (work/'core').mkdir(); (work/'tests').mkdir()
    for file in ("EngineeringReadPolicy.swift", "EngineeringCreatePolicy.swift", "EngineeringReadSession.swift", "EngineeringFileChecks.swift", "EngineeringPatchPolicy.swift", "EngineeringAnalysisPolicy.swift"):
        shutil.copyfile(ROOT/'app/Sources/MainCore'/file,work/'core'/file)
    for file in ("EngineeringInspectorFixture.swift", "EngineeringFileChecksTests.swift", "EngineeringReadPolicyTests.swift", "EngineeringReadNativeTests.swift", "EngineeringPatchPolicyTests.swift", "EngineeringPatchSessionTests.swift", "EngineeringPatchHandoffTests.swift", "EngineeringCreateTests.swift"):
        shutil.copyfile(ROOT/'app/Tests/MainCoreTests'/file,work/'tests'/file)
    (work/'Package.swift').write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name:"PortableEngineeringRead", targets:[.target(name:"MainCore",path:"core"),
 .testTarget(name:"ReadTests",dependencies:["MainCore"],path:"tests")])
''')
    subprocess.run(['swift','test','--jobs','2',*sys.argv[1:]],cwd=work,check=True)
