#!/usr/bin/env python3
"""Offline local usage tests with actual LocalProvider and mock-only dependencies."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from portable_retrieval import prepare, between, CORE, TESTS

with tempfile.TemporaryDirectory(prefix="main-usage-local-") as name:
    work = Path(name)
    prepare(work)
    for path in (work/'tests').glob('*.swift'):
        path.unlink()
    (work/'core/Support.swift').write_text('import Foundation\nimport MainDomain\n')
    for name in ('Commands', 'Conversation', 'AgentServiceWriteIngress', 'AgentChatCommand', 'AgentServiceReadRequest', 'AgentMission', 'AppCapabilitiesQuery', 'AgentMissionModelContract', 'AgentMemoryTool', 'AgentLoop', 'ThoughtInbox', 'MainRouteCommand', 'Planner', 'Modules', 'ActivityLanguage',
                 'ReadOnlyChecks', 'ActionRequest', 'ActionResolver', 'DayBrief',
                 'AppointmentDraft', 'ReceiptGuard', 'PersonalContext', 'History',
                 'DualChatPair', 'OpenRouterProvider', 'OpenRouterContextPlanner', 'ModelAutoRouteHost', 'ModelAutoRoutePolicy', 'ModelRoutingAdvisor', 'ModelRoutingInventory', 'ModelRouting', 'ModelBudgetLedger', 'ModelBudgetAuthority', 'WorkPairArchive', 'TemporaryDialogue', 'GeminiProbe', 'Candidates', 'SimpleTaskCommand', 'VoiceRateCommand', 'ChatHistoryCommand', 'TodoistCommand', 'CalendarRead', 'CalendarChatRequest'):
        shutil.copyfile(CORE/(name+'.swift'), work/'core'/(name+'.swift'))
    (work/'core/Dialogue.swift').write_text('import MainDomain\n' + (CORE/'Dialogue.swift').read_text())
    (work/'core/LocalProvider.swift').write_text('import FoundationNetworking\n' + (CORE/'LocalProvider.swift').read_text())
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

    for name in ('LocalModelSelectionTests', 'ModelUsageTelemetryTests', 'OpenRouterContextDialogueTests', 'ModelAutoRouteHostTests'):
        shutil.copyfile(TESTS/(name+'.swift'), work/'tests'/(name+'.swift'))
    subprocess.run(['swift','test','--jobs','3','--filter','LocalModelSelectionTests|ModelUsageTelemetryTests|OpenRouterContextDialogueTests|ModelAutoRouteHostTests',*sys.argv[1:]], cwd=work, check=True)
