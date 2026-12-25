#!/usr/bin/env python3
"""Exercise real read-only window calculations and Schedule.validate on Linux.
The native full Conversation entry test is not part of this portable check.
"""
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile
import dot_portable_planner as planner
import portable_retrieval as portable


def prepare(work):
    planner.prepare(work)
    shutil.copyfile(portable.CORE / 'ReadOnlyChecks.swift', work / 'core/ReadOnlyChecks.swift')
    support = work / 'core/Support.swift'
    commands = (portable.CORE / 'Commands.swift').read_text()
    contents = support.read_text()
    declaration = portable.between(commands, 'package enum Intent: Sendable {', '    package static var zone')
    contents = contents.replace('package enum Intent {\n', declaration)
    missing = portable.between(commands, '    package static func due', '    private static func clean')
    contents = contents.rstrip()[:-1] + missing + '}\nstruct Conversation {}\n'
    support.write_text(contents)
    tests = (portable.TESTS / 'DotWindowSafetyTests.swift').read_text()
    tests = tests[:tests.index('    @Test func windowSafetyAlsoAppliesAtDialogueEntry')] + '}\n'
    (work / 'tests/WindowSafety.swift').write_text(tests)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--disable-sandbox', action='store_true',
                        help='Only when outer environment provides isolation')
    parser.add_argument('--compare-ref')
    args = parser.parse_args()
    command = ['swift', 'test', '--jobs', '3', '--filter', 'DotWindowSafetyTests']
    if args.disable_sandbox:
        command.append('--disable-sandbox')
    with tempfile.TemporaryDirectory(prefix='main-window-') as name:
        work = Path(name)
        prepare(work)
        if args.compare_ref:
            prior = subprocess.check_output(
                ['git', 'show', args.compare_ref + ':app/Sources/MainCore/ReadOnlyChecks.swift'], cwd=portable.ROOT)
            original = (work / 'core/ReadOnlyChecks.swift').read_bytes()
            (work / 'core/ReadOnlyChecks.swift').write_bytes(prior)
            result = subprocess.run(command, cwd=work, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, text=True)
            print(result.stdout)
            if result.returncode == 0 or 'Test run with 2 tests in 1 suite failed' not in result.stdout:
                raise RuntimeError('Expected previously failing assertions were not established')
            (work / 'core/ReadOnlyChecks.swift').write_bytes(original)
        subprocess.run(command, cwd=work, check=True)
        oracle = command.copy()
        oracle[oracle.index('DotWindowSafetyTests')] = 'DotPlannerOracleTests'
        subprocess.run(oracle, cwd=work, check=True)


if __name__ == '__main__':
    main()
