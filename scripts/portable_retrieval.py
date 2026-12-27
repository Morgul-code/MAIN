#!/usr/bin/env python3
"""Isolated lexical diagnostic on Linux Swift 6.4.2, not native/privacy acceptance.

Usage: python3 scripts/portable_retrieval.py [--disable-sandbox]
Pass --disable-sandbox only if the enclosing environment already provides isolation.
No external dependencies, model downloads, account, or user data.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CORE = ROOT / 'app/Sources/MainCore'
TESTS = ROOT / 'app/Tests/MainCoreTests'


def between(source, first, last):
    return source[source.index(first):source.index(last)]


def prepare(work):
    for sub in ('domain', 'core', 'tests'):
        (work / sub).mkdir()
    for name in ('Activities', 'Domain', 'Planning', 'Study', 'GradeForecast'):
        shutil.copyfile(ROOT / 'engine' / (name + '.swift'), work / 'domain' / (name + '.swift'))
    policy = (ROOT / 'engine/Policy.swift').read_text()
    (work / 'domain/Support.swift').write_text(
        'import Foundation\n' + between(policy, 'package enum Codec', 'package struct ProfileKeys')
        + policy[policy.index('extension String {'):] + '''
package extension Record {
    static func portableFixture(owner: UUID, now: Date, index: Int, draft: Draft) -> Record {
        Record(id: UUID(), owner: owner, created: now, updated: now, revision: 1, cursor: index+1,
               history: [Version(number: 1, saved: now, origin: .editor, data: draft)])
    }
}
''')
    for name in ('RussianInflection', 'SearchTerms', 'MemoryRanker', 'EvidenceSufficiency', 'OperationStatus', 'UsableEvidence', 'SourceClaimIndex', 'WeekReview', 'FocusSession', 'PlanLoad', 'ModuleReview', 'GoalReview', 'TaskTriage', 'ModelRouting', 'ModelBudgetLedger', 'ModelUsageTelemetry', 'ReviewedContextHandoff', 'EngineeringReadPolicy'):
        shutil.copyfile(CORE / (name + '.swift'), work / 'core' / (name + '.swift'))
    # Deliberately exclude platform-bound provider and command routing. Keep the
    # actual authorization rules and selection implementation; not a security test.
    source = (CORE / 'PersonalContext.swift').read_text()
    source = source.replace(between(source, '    @MainActor func permits', '    private static let riskyInstruction'), '')
    source = source.replace(between(source, '    static func allowed', '    static func authorizedRows'), '')
    source = source.replace('let eligible = allowed(question, records: records, mode: mode, audience: audience, now: now)',
                            'let eligible = authorizedRows(records, mode: mode, audience: audience, now: now)')
    (work / 'core/PersonalContext.swift').write_text(source)
    commands = (CORE / 'Commands.swift').read_text()
    dialogue = (CORE / 'Dialogue.swift').read_text()
    (work / 'core/Support.swift').write_text('import Foundation\nimport MainDomain\n'
        + between(dialogue, 'package enum Mode:', 'package enum Failure:') + 'package enum Intent {\n'
        + between(commands, '    package static var zone', '    package static func due')
        + between(commands, '    static func capture', '    package static func parse') + '}\n')
    (work / 'tests/Examples.swift').write_text('''import Foundation
import MainDomain
struct Examples {
    let owner = UUID()
    let day = Schedule.day(Date().addingTimeInterval(86400))
    var now: Date { at(8) }
    func at(_ h: Int, _ m: Int = 0) -> Date { day.addingTimeInterval(Double(h*60+m)*60) }
    func task(_ title: String, _ minutes: Int, at: Date? = nil, type: BlockType = .flexible) -> Draft {
        var d = Draft(title, kind: .task); d.booking = Booking(minutes, start: at, type: type); return d
    }
    func snapshot(_ entries: [Draft]) throws -> Snapshot {
        var state = Snapshot(owner: owner)
        for draft in entries { try append(draft, to: &state) }
        return state
    }
    func append(_ draft: Draft, to state: inout Snapshot) throws {
        try draft.validate()
        state.records.append(Record.portableFixture(owner: owner, now: now, index: state.records.count, draft: draft))
    }
}
''')
    diagnostic = (TESTS / 'DotRetrievalDiagnosticsTests.swift').read_text().replace(
        'PersonalContext.allowed(question, records: rows,', 'PersonalContext.authorizedRows(rows,')
    original = '''for (question, expected) in examples {
            try inspect(question, expected: expected, rows: rows, f: f)
        }'''
    assert original in diagnostic, 'Diagnostic template changed; review adapter.'
    diagnostic = diagnostic.replace(original, '''var tp=0, wanted=0, returned=0, empty=0, totalEmpty=0
        for (question, expected) in examples {
            let actual = PersonalContext.retrieve(question, records: rows, mode: .local, now: f.now).ids
            let expectedIDs = Set(expected.map { rows[$0].id })
            tp += expectedIDs.intersection(actual).count; wanted += expected.count; returned += actual.count
            if expected.isEmpty { totalEmpty += 1; if actual.isEmpty { empty += 1 } }
            try inspect(question, expected: expected, rows: rows, f: f)
        }
        print("PORTABLE METRICS", label, "TP",tp,"wanted",wanted,"returned",returned,"empty",empty,"totalEmpty",totalEmpty)
        #expect(tp == wanted && tp == returned && empty == totalEmpty)''')
    (work / 'tests/Diagnostics.swift').write_text(diagnostic)
    shutil.copyfile(TESTS / 'DeterministicInflectionTests.swift', work / 'tests/Inflection.swift')
    shutil.copyfile(TESTS / 'TypedEvidenceTests.swift', work / 'tests/TypedEvidenceTests.swift')
    shutil.copyfile(TESTS / 'SourceClaimIndexTests.swift', work / 'tests/SourceClaimIndexTests.swift')
    shutil.copyfile(TESTS / 'OperationStatusTests.swift', work / 'tests/OperationStatusTests.swift')
    shutil.copyfile(TESTS / 'WeekReviewTests.swift', work / 'tests/WeekReviewTests.swift')
    shutil.copyfile(TESTS / 'FocusSessionTests.swift', work / 'tests/FocusSessionTests.swift')
    shutil.copyfile(TESTS / 'GradeForecastTests.swift', work / 'tests/GradeForecastTests.swift')
    shutil.copyfile(TESTS / 'PlanLoadTests.swift', work / 'tests/PlanLoadTests.swift')
    shutil.copyfile(TESTS / 'ModuleReviewTests.swift', work / 'tests/ModuleReviewTests.swift')
    shutil.copyfile(TESTS / 'GoalReviewTests.swift', work / 'tests/GoalReviewTests.swift')
    shutil.copyfile(TESTS / 'TaskTriageTests.swift', work / 'tests/TaskTriageTests.swift')
    shutil.copyfile(TESTS / 'DotCompoundBudgetTests.swift', work / 'tests/DotCompoundBudgetTests.swift')
    shutil.copyfile(TESTS / 'DotExactMemoryTests.swift', work / 'tests/DotExactMemoryTests.swift')
    shutil.copyfile(TESTS / 'DotCandidateBrowseTests.swift', work / 'tests/DotCandidateBrowseTests.swift')
    shutil.copyfile(TESTS / 'DotEvidenceGraphTests.swift', work / 'tests/DotEvidenceGraphTests.swift')
    shutil.copyfile(TESTS / 'DotClarificationCardsTests.swift', work / 'tests/DotClarificationCardsTests.swift')
    source_tests = (TESTS / 'DotSourceNavigationTests.swift').read_text()
    source_tests = source_tests[:source_tests.index('    @MainActor @Test func workspaceSourceCannotBeReusedAfterRevocationOrReconnect')] + '}\n'
    (work / 'tests/DotSourceNavigationTests.swift').write_text(source_tests)
    # Exercise exact packing/privacy budget case; only fixture construction is
    # adapted because the portable environment lacks the native policy store.
    context_tests = (TESTS / 'ContextTests.swift').read_text()
    budget = between(context_tests, '        // Preserve the original four-record budget', '    @Test func contradictionsAndHypotheses')
    (work / 'tests/ContextPackingTests.swift').write_text("""import Foundation
import MainDomain
import Testing
@testable import MainCore
@MainActor struct ContextPackingTests {
    private func fixtures(_ data: [Draft]) throws -> [Record] { try Examples().snapshot(data).records }
    @Test func completeRowsOrLocalCards() throws {
""" + budget + '}\n')
    shutil.copyfile(TESTS / 'DotMetamorphicMemoryTests.swift', work / 'tests/DotMetamorphicMemoryTests.swift')
    (work / 'Package.swift').write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name:"PortableMAIN", targets:[.target(name:"MainDomain",path:"domain"),
    .target(name:"MainCore",dependencies:["MainDomain"],path:"core"),
    .testTarget(name:"PortableTests",dependencies:["MainCore","MainDomain"],path:"tests")])
''')


if __name__ == '__main__':
    if sys.argv[1:] not in ([], ['--disable-sandbox']):
        sys.exit(__doc__)
    with tempfile.TemporaryDirectory(prefix='main-portable-') as name:
        work = Path(name)
        prepare(work)
        subprocess.run(['swift', 'test', '--jobs', '3', *sys.argv[1:]], cwd=work, check=True)
