#!/usr/bin/env python3
"""Read-only Todoist API contract and time conversion; no real service or token."""
from pathlib import Path
import tempfile, shutil, subprocess, sys
from portable_retrieval import prepare, CORE, TESTS, between
with tempfile.TemporaryDirectory(prefix="main-todoist-") as name:
    work = Path(name)
    prepare(work)
    s=(CORE/"TodoistReader.swift").read_text()
    (work/"core"/"TodoistReader.swift").write_text("import FoundationNetworking\n"+s)
    dialogue=(CORE/"Dialogue.swift").read_text()
    transport=(CORE/"Transport.swift").read_text()
    (work/"core"/"TodoistTransport.swift").write_text("import Foundation\nimport FoundationNetworking\n" +
        between(dialogue,"package enum Failure:", "package struct Turn:") +
        between(transport,"struct Reply", "private final class NoRedirect:") +
        """
@MainActor final class HTTP: Transport {
    func fetch(_ request: URLRequest) async throws -> Reply { throw Failure.denied }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws { throw Failure.denied }
}
""")
    shutil.copyfile(TESTS/"TodoistReaderTests.swift",work/"tests"/"TodoistReaderTests.swift")
    subprocess.run(["swift","test","--jobs","3","--filter","TodoistReaderTests",*sys.argv[1:]],cwd=work,check=True)
