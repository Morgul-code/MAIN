#!/usr/bin/env python3
"""Synthetic Foundation-only observation/attention tests, no network/real data."""
import pathlib, shutil, subprocess, sys, tempfile
if sys.argv[1:] not in ([], ['--disable-sandbox']):
    sys.exit(__doc__)
root = pathlib.Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix='main-observation-') as name:
    work = pathlib.Path(name)
    (work/'core').mkdir(); (work/'tests').mkdir()
    for filename in ['ObservationEngine.swift', 'AttentionEngine.swift', 'AttentionDigest.swift', 'AttentionInbox.swift', 'ForegroundObservationSchedule.swift', 'ForegroundCacheSession.swift', 'GitHubPublicInspector.swift', 'LocalDomainObservationRules.swift', 'ManualWorkActivity.swift', 'TodoistObservationLease.swift', 'DialogueObservationPolicy.swift']:
        shutil.copyfile(root/'app/Sources/MainCore'/filename, work/'core'/filename)
    shutil.copyfile(root/'app/Tests/MainCoreTests/AttentionDigestTests.swift', work/'tests/AttentionDigestTests.swift')
    shutil.copyfile(root/'app/Tests/MainCoreTests/AttentionInboxTests.swift', work/'tests/AttentionInboxTests.swift')
    shutil.copyfile(root/'app/Tests/MainCoreTests/ObservationEngineTests.swift', work/'tests/ObservationEngineTests.swift')
    shutil.copyfile(root/'app/Tests/MainCoreTests/ForegroundObservationScheduleTests.swift', work/'tests/ForegroundObservationScheduleTests.swift')
    shutil.copyfile(root/'app/Tests/MainCoreTests/ForegroundCacheSessionTests.swift', work/'tests/ForegroundCacheSessionTests.swift')
    shutil.copyfile(root/'app/Tests/MainCoreTests/GitHubPublicInspectorTests.swift', work/'tests/GitHubPublicInspectorTests.swift')
    shutil.copyfile(root/'app/Tests/MainCoreTests/LocalDomainObservationRulesTests.swift', work/'tests/LocalDomainObservationRulesTests.swift')
    shutil.copyfile(root/'app/Tests/MainCoreTests/ManualWorkActivityTests.swift', work/'tests/ManualWorkActivityTests.swift')
    shutil.copyfile(root/'app/Tests/MainCoreTests/TodoistObservationLeaseTests.swift', work/'tests/TodoistObservationLeaseTests.swift')
    shutil.copyfile(root/'app/Tests/MainCoreTests/DialogueObservationPolicyTests.swift', work/'tests/DialogueObservationPolicyTests.swift')
    (work/'Package.swift').write_text('// swift-tools-version: 6.2\nimport PackageDescription\nlet package = Package(name:"ObservationTests", targets:[.target(name:"MainCore",path:"core"),.testTarget(name:"ObservationTests",dependencies:["MainCore"],path:"tests")])\n')
    subprocess.run(['swift','test','--jobs','2',*sys.argv[1:]], cwd=work, check=True)
