#!/usr/bin/env python3
"""Run the actual pure scheduling and agenda rendering implementation on Linux.
Not a replacement for native PolicyEngine signing, persistence, SwiftUI, or CI.
Optional --compare-ref executes the same test against an earlier planner source.
"""
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile
import portable_retrieval as portable

ROOT = portable.ROOT
CORE = portable.CORE
TESTS = portable.TESTS


def prepare(work):
    portable.prepare(work)
    shutil.copyfile(CORE / 'Planner.swift', work / 'core/Planner.swift')
    # Preserve real Schedule.validate for all fixture creations. The portable
    # fixture skips cryptographic approvals and persistence by design.
    fixture = work / 'tests/Examples.swift'
    content = fixture.read_text()
    old = """        state.records = try entries.enumerated().map { i,d in
            try d.validate()
            return Record.portableFixture(owner: owner, now: now, index: i, draft: d)
        }"""
    new = """        for (i,d) in entries.enumerated() {
            try d.validate()
            try Schedule.validate(.init(d.isTask ? .createTask : .remember, data: d), records: state.records, now: now)
            state.records.append(Record.portableFixture(owner: owner, now: now, index: i, draft: d))
        }"""
    assert old in content, 'Review changed fixture'
    fixture.write_text(content.replace(old, new))
    case = portable.between((TESTS / 'PlanningTests.swift').read_text(),
                            '    @Test func agendaDatesAndTruncatedListsAreExplicit',
                            '    @Test func collisionRecheckedAtExecution')
    (work / 'tests/PlanningAudit.swift').write_text(
        'import Foundation\nimport MainDomain\nimport Testing\n@testable import MainCore\n'
        'struct PortablePlanningAudit {\n' + case + '}\n')
    shutil.copyfile(TESTS / 'DotPlannerOracleTests.swift', work / 'tests/PlannerOracle.swift')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--disable-sandbox', action='store_true',
                        help='Only when outer environment provides isolation')
    parser.add_argument('--compare-ref', help='Earlier git revision to compare')
    args = parser.parse_args()
    command = ['swift', 'test', '--jobs', '3', '--filter', 'PortablePlanningAudit']
    if args.disable_sandbox:
        command.append('--disable-sandbox')
    with tempfile.TemporaryDirectory(prefix='main-planning-') as name:
        work = Path(name)
        prepare(work)
        subprocess.run(command, cwd=work, check=True)
        oracle = command.copy()
        oracle[oracle.index('PortablePlanningAudit')] = 'DotPlannerOracleTests'
        subprocess.run(oracle, cwd=work, check=True)
        if args.compare_ref:
            prior = subprocess.check_output(
                ['git', 'show', args.compare_ref + ':app/Sources/MainCore/Planner.swift'], cwd=ROOT)
            (work / 'core/Planner.swift').write_bytes(prior)
            result = subprocess.run(command, cwd=work, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, text=True)
            print(result.stdout)
            # Build errors do not establish a regression.
            if result.returncode == 0 or 'Test run with 1 test in 1 suite failed' not in result.stdout:
                raise RuntimeError('Expected previously failing assertion was not established')
            print('Candidate passes; predecessor fails the identical synthetic test.')


if __name__ == '__main__':
    main()
