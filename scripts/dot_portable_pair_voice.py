#!/usr/bin/env python3
"""Production dual-chat and voice lifecycle on Linux Swift.
No macOS UI, microphone, audible output, Keychain, model, account or network.
The audio interfaces and transport are synthetic; this is not native audio acceptance.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from portable_retrieval import prepare, between, CORE, TESTS

with tempfile.TemporaryDirectory(prefix="main-pair-voice-") as name:
    work = Path(name)
    prepare(work)
    for path in (work/'tests').glob('*.swift'):
        path.unlink()
    (work/'core/Support.swift').write_text('import Foundation\nimport MainDomain\n')
    for name in ('Commands', 'Conversation', 'AgentServiceWriteIngress', 'AgentChatCommand', 'AgentServiceReadRequest', 'AgentMission', 'AppCapabilitiesQuery', 'AgentMissionModelContract', 'AgentMemoryTool', 'AgentLoop', 'ThoughtInbox', 'MainRouteCommand', 'Planner', 'Modules', 'ActivityLanguage',
                 'ReadOnlyChecks', 'ActionRequest', 'ActionResolver', 'DayBrief',
                 'AppointmentDraft', 'ReceiptGuard', 'PersonalContext', 'History',
                 'DualChatPair', 'OpenRouterProvider', 'OpenRouterContextPlanner', 'ModelRouting', 'ModelBudgetLedger', 'ModelBudgetAuthority', 'WorkPairArchive', 'TemporaryDialogue', 'GeminiProbe', 'Candidates', 'SimpleTaskCommand', 'VoiceRateCommand', 'ChatHistoryCommand', 'TodoistCommand', 'CalendarRead', 'CalendarChatRequest'):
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
    (work/'app').mkdir()
    root = CORE.parents[2]
    for name in ('VoiceSession','SpokenText','PairVoiceController','InterruptionDetector'):
        shutil.copyfile(root/'app/Sources/MainApp'/(name+'.swift'), work/'app'/(name+'.swift'))
    (work/'app/Stubs.swift').write_text('''import Foundation

@MainActor protocol InterruptionInput: AnyObject, Sendable {
    func start(device: String, triggered: @escaping @MainActor @Sendable () -> Void, failed: @escaping @MainActor @Sendable () -> Void) async throws
    func cancel()
    func stop() async
    var failureWasClassifier: Bool { get }
    func setPlaybackText(_ text: String)
    func takeDetectedPhrase() -> String?
}
extension InterruptionInput { var failureWasClassifier: Bool { false }; func setPlaybackText(_ text: String) {}; func takeDetectedPhrase() -> String? { nil } }
@MainActor final class BargeInCapture: InterruptionInput {
    func start(device: String, triggered: @escaping @MainActor @Sendable () -> Void, failed: @escaping @MainActor @Sendable () -> Void) async throws { fatalError("No physical input permitted") }
    func cancel() {}
    func stop() async {}
}
@MainActor final class MacDictation: DictationInput {
    static var foreground: Bool { false }
    var detectsPauses = false
    func recognize(device: String, started: @escaping @MainActor () -> Void) async throws -> String { fatalError("No physical input permitted") }
    func finish() {}
    func cancel() {}
}
@MainActor final class MacSpeech: SpeechOutput {
    func speak(_ text: String, voice: String, speed: Double, finished: @escaping @MainActor () -> Void) throws { fatalError("No physical audio output permitted") }
    func stop() {}
}
enum PiperRenderer {
    enum Speaker: String { case denis, dmitri, ruslan; var installed: Bool { false } }
}
@MainActor final class PiperSpeech {
    func start(_ text: String, speed: Double, speaker: PiperRenderer.Speaker, started: @escaping @MainActor () -> Void, finished: @escaping @MainActor () -> Void, failed: @escaping @MainActor (Bool) -> Void) { fatalError("No physical audio output permitted") }
    func stop() {}
}
''')
    shutil.copyfile(root/'app/Tests/MainCoreTests/WorkPairOpenRouterTests.swift',work/'tests/WorkPairOpenRouterTests.swift')
    shutil.copyfile(root/'app/Tests/MainCoreTests/WorkPairArchiveTests.swift',work/'tests/WorkPairArchiveTests.swift')
    shutil.copyfile(root/'app/Tests/MainAppTests/PairVoiceTests.swift',work/'tests/PairVoiceTests.swift')
    shutil.copyfile(root/'app/Tests/MainAppTests/SpokenFormattingTests.swift',work/'tests/SpokenFormattingTests.swift')
    detector_tests=(root/'app/Tests/MainAppTests/VoiceInterruptionTests.swift').read_text()
    (work/'tests/InterruptionDetectorTests.swift').write_text('import Testing\n@testable import MainApp\n' + between(detector_tests, 'struct InterruptionDetectorTests', '@MainActor private final class InterruptionTestInput'))
    package=(work/'Package.swift').read_text().replace('.testTarget(name:"PortableTests",dependencies:["MainCore","MainDomain"],path:"tests")','.target(name:"MainApp",dependencies:["MainCore"],path:"app"), .testTarget(name:"PortableTests",dependencies:["MainApp","MainCore","MainDomain"],path:"tests")')
    (work/'Package.swift').write_text(package)
    subprocess.run(['swift','test','--jobs','3','--filter','PairVoiceTests|InterruptionDetectorTests|SpokenFormattingTests|WorkPairOpenRouterTests|WorkPairArchiveTests',*sys.argv[1:]], cwd=work, check=True)
