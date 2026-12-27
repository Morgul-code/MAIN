#!/usr/bin/env python3
"""Synthetic Foundation-only manual metadata tests, no network/real data."""
import pathlib, shutil, subprocess, sys, tempfile
if sys.argv[1:] not in ([], ['--disable-sandbox']):
    sys.exit(__doc__)
root = pathlib.Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix='main-manual-observation-') as name:
    work = pathlib.Path(name)
    (work/'core').mkdir(); (work/'tests').mkdir()
    for filename in ['ObservationEngine.swift', 'ManualWorkActivity.swift', 'ManualObservationImport.swift']:
        shutil.copyfile(root/'app/Sources/MainCore'/filename, work/'core'/filename)
    shutil.copyfile(root/'app/Tests/MainCoreTests/ManualObservationImportTests.swift', work/'tests/ManualObservationImportTests.swift')
    (work/'Package.swift').write_text('// swift-tools-version: 6.2\nimport PackageDescription\nlet package = Package(name:"ObservationTests", targets:[.target(name:"MainCore",path:"core"),.testTarget(name:"ObservationTests",dependencies:["MainCore"],path:"tests")])\n')
    subprocess.run(['swift','test','--jobs','2',*sys.argv[1:]], cwd=work, check=True)
