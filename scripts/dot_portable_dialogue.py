#!/usr/bin/env python3
"""Offline Linux dialogue regression, not native macOS/security acceptance.

Uses production Dialogue, History, LocalProvider stream, PersonalContext and
MemorySearch with scripted HTTP. The cloud/provider-candidate paths are
excluded; real HTTP is deliberately unavailable. No account or model.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from portable_retrieval import prepare, between, CORE, TESTS

def main():
    if sys.argv[1:] not in ([], ['--disable-sandbox']):
        sys.exit(__doc__)
    with tempfile.TemporaryDirectory(prefix='main-dialogue-portable-') as name:
        work = Path(name)
        prepare(work)
        # Native-only fixtures are replaced by the synthetic portable fixtures.
        for path in (work/'tests').glob('*.swift'):
            if path.name != 'Examples.swift': path.unlink()
        # Exact command and provider contracts now used by Dialogue. Native
        # file decoding and network I/O remain intentionally unavailable.
        (work/'core/Support.swift').write_text('import Foundation\nimport MainDomain\n')
        for name in ('Commands', 'Conversation', 'AgentServiceWriteIngress', 'AgentChatCommand', 'AgentServiceReadRequest', 'AgentMission', 'AppCapabilitiesQuery', 'AgentMissionModelContract', 'AgentMemoryTool', 'AgentLoop', 'ThoughtInbox', 'MainRouteCommand', 'Planner', 'Modules', 'ActivityLanguage',
                     'ReadOnlyChecks', 'ActionRequest', 'ActionResolver', 'DayBrief',
                     'AppointmentDraft', 'ReceiptGuard', 'PersonalContext', 'History',
                     'TemporaryDialogue', 'Candidates', 'SimpleTaskCommand', 'VoiceRateCommand',
                     'ChatHistoryCommand', 'TodoistCommand', 'CalendarRead', 'CalendarChatRequest'):
            shutil.copyfile(CORE/(name+'.swift'), work/'core'/(name+'.swift'))
        (work/'core/Dialogue.swift').write_text('import MainDomain\n' + (CORE/'Dialogue.swift').read_text())
        (work/'core/LocalProvider.swift').write_text('import FoundationNetworking\n' + (CORE/'LocalProvider.swift').read_text())
        (work/'core/GeminiProbe.swift').write_text('import FoundationNetworking\n' + (CORE/'GeminiProbe.swift').read_text())
        (work/'core/MemorySearch.swift').write_text((CORE/'MemorySearch.swift').read_text().replace('import Accelerate','import FoundationNetworking'))
        (work/'core/Attachment.swift').write_text('import Foundation\n' + between((CORE/'Attachment.swift').read_text(), 'package enum AttachmentIssue:', '    package static func read(') + '}\n')
        receipt = between((CORE/'Workspace.swift').read_text(), 'package enum Delivery:', 'package struct PendingWrite:')
        transport = between((CORE/'Transport.swift').read_text(), 'struct Reply', 'private final class NoRedirect:')
        (work/'core/OfflineAdapters.swift').write_text('''import Foundation
import FoundationNetworking
import MainDomain
''' + receipt + transport + '''
enum vDSP {
    static func dot(_ a: [Float], _ b: [Float]) -> Float { zip(a,b).reduce(0) { $0 + $1.0 * $1.1 } }
}
@MainActor final class PlanProvider: AIProvider {
    var capabilities: Capabilities { .init(mode: .cloud, model: "", problem: .denied) }
    var audience: String? { nil }
    var sessionID: UUID? { nil }
    func stream(_ messages: [Turn], emit: @escaping Emit) async throws { throw Failure.denied }
    func extract(_ source: String, emit: @escaping Emit) async throws { throw Failure.denied }
}
@MainActor final class HTTP: Transport {
    init(local: Bool = false) {}
    func fetch(_ request: URLRequest) async throws -> Reply { throw Failure.denied }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws { throw Failure.denied }
}
''')
        stub = between((TESTS/'Simulators.swift').read_text(), '@MainActor final class StubHTTP:', '    func discovery()')
        (work/'tests/StubHTTP.swift').write_text('''import Foundation
import FoundationNetworking
@testable import MainCore
''' + stub + '''    func localCatalog(digest: String = LocalProvider.digest) throws {
        try enqueue(["models": [["name": LocalProvider.tag, "digest": digest]]])
    }
}
''')
        shutil.copyfile(TESTS/'DotCompoundDialogueTests.swift', work/'tests/DotCompoundDialogueTests.swift')
        shutil.copyfile(TESTS/'ReviewedContextHandoffTests.swift', work/'tests/ReviewedContextHandoffTests.swift')
        subprocess.run(['swift','test','--jobs','3','--filter','DotCompoundDialogueTests|ReviewedContextHandoffTests',*sys.argv[1:]], cwd=work, check=True)

if __name__ == '__main__':
    main()
