import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class ArchiveLocalRecorder: AIProvider {
    let identity: String
    var captured: [[Turn]] = []
    var response = "Независимый синтетический ответ"
    var suspended = false
    init(_ identity: String) { self.identity = identity }
    var capabilities: Capabilities { .init(mode: .local, model: identity, problem: nil) }
    func stream(_ messages: [Turn], emit: @escaping Emit) async throws {
        captured.append(messages)
        if suspended { try await Task.sleep(for: .seconds(30)) }
        try Task.checkCancellation()
        emit(response)
    }
}

@MainActor private final class ArchiveGeminiRecorder: Transport {
    let model: GeminiProbe.Model
    var requests: [URLRequest] = []
    init(_ model: GeminiProbe.Model) { self.model = model }
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        return Reply(status: 200, body: try JSONSerialization.data(withJSONObject: [
            "modelVersion": model.rawValue,
            "candidates": [["finishReason": "STOP",
                            "content": ["role": "model", "parts": [["text": "Синтетический независимый ответ"]]]]]
        ]))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        throw URLError(.unsupportedURL)
    }
}

@MainActor struct WorkPairArchiveTests {
    private func localPair() -> DualChatPair { DualChatPair(factory: { ArchiveLocalRecorder($0.rawValue) }) }
    private func send(_ lane: DualChatLane, _ text: String) async throws {
        lane.dialogue.draft = text
        let sent = try #require(try lane.send())
        await sent.value
    }
    private func recorder(_ lane: DualChatLane) throws -> ArchiveLocalRecorder {
        try #require(lane.dialogue.provider as? ArchiveLocalRecorder)
    }
    private func codec(_ archive: WorkPairArchive) throws -> WorkPairArchive {
        try JSONDecoder().decode(WorkPairArchive.self, from: JSONEncoder().encode(archive))
    }

    @Test func sameModelSeparateLanesAndPerModelDraftsRestoreAndSendOnlyOnRequest() async throws {
        let pair = localPair(), scope = UUID()
        try pair.bindProfile(scope, archive: nil)
        #expect(pair.right.choose(.compact))
        try await send(pair.left, "Синтетический маркер LEFT_314")
        try await send(pair.right, "Синтетический маркер RIGHT_271")
        pair.left.dialogue.draft = "Левый черновик"
        pair.right.dialogue.draft = "Правый черновик"
        #expect(pair.left.choose(.balanced))
        try await send(pair.left, "Синтетический маркер BALANCED_123")
        pair.left.dialogue.draft = "Отдельный черновик модели"
        #expect(pair.left.choose(.compact))
        let archive = try codec(pair.checkpoint(profile: scope).archive)
        #expect(archive.valid && archive.sessionCount == 3 && archive.cloudBinding == nil)
        let reopened = localPair()
        try reopened.bindProfile(UUID(), archive: archive)
        #expect(reopened.left.selected == .compact && reopened.right.selected == .compact)
        #expect(reopened.left.dialogue.draft == "Левый черновик")
        #expect(reopened.right.dialogue.draft == "Правый черновик")
        #expect(reopened.left.dialogue.transcript.contains("LEFT_314"))
        #expect(!reopened.left.dialogue.transcript.contains("RIGHT_271"))
        #expect(reopened.right.dialogue.transcript.contains("RIGHT_271"))
        #expect(!reopened.right.dialogue.transcript.contains("LEFT_314"))
        #expect(try recorder(reopened.left).captured.isEmpty)
        #expect(try recorder(reopened.right).captured.isEmpty)
        #expect(reopened.left.choose(.balanced))
        #expect(reopened.left.dialogue.draft == "Отдельный черновик модели")
        #expect(reopened.left.dialogue.transcript.contains("BALANCED_123"))
        #expect(reopened.left.choose(.compact))
        try await send(reopened.left, "Уточни этот тестовый материал")
        let requests = try recorder(reopened.left).captured
        #expect(requests.count == 1 && requests[0].contains { $0.content.contains("LEFT_314") })
        #expect(!requests[0].contains { $0.content.contains("RIGHT_271") || $0.content.contains("BALANCED_123") })
        #expect(try recorder(reopened.right).captured.isEmpty)
    }

    @Test func protectedPartialAndSensitiveDataCannotBeArchived() async throws {
        let pair = localPair(), scope = UUID()
        try pair.bindProfile(scope, archive: nil)
        try await send(pair.left, "Обычная синтетическая реплика")
        pair.left.dialogue.localReply("Запрос MAIN", "НЕ ПЕРЕНОСИТЬ ЛОКАЛЬНЫЙ РЕЗУЛЬТАТ")
        pair.left.dialogue.draft = "password: fixture-hidden"
        #expect(pair.right.choose(.compact))
        let right = try recorder(pair.right)
        right.suspended = true
        pair.right.dialogue.draft = "Незаконченный синтетический вопрос"
        let task = try #require(try pair.right.send())
        pair.right.stop()
        await task.value
        let checkpoint = try pair.checkpoint(profile: scope)
        let bytes = try JSONEncoder().encode(checkpoint.archive)
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(checkpoint.omitted >= 3)
        #expect(!text.contains("fixture-hidden") && !text.contains("НЕ ПЕРЕНОСИТЬ"))
        #expect(checkpoint.archive.left.sessions.first?.rows.count == 1)
        #expect(checkpoint.archive.left.sessions.first?.draft.isEmpty == true)
        #expect(checkpoint.archive.right.sessions.first?.rows.isEmpty == true)
        #expect(checkpoint.archive.right.sessions.first?.draft == "Незаконченный синтетический вопрос")
    }

    @Test func profileSwitchAndExplicitDeletionInvalidateOldState() async throws {
        let pair = localPair(), profile = UUID()
        try pair.bindProfile(profile, archive: nil)
        try await send(pair.left, "Синтетический контекст A")
        #expect(pair.right.choose(.compact))
        pair.right.dialogue.draft = "Черновик B"
        let onlyOther = try pair.checkpoint(profile: profile, removing: pair.left).archive
        #expect(onlyOther.left.sessions.isEmpty && onlyOther.right.sessions.count == 1)
        pair.left.resetSelected()
        let next = UUID()
        try pair.bindProfile(next, archive: nil)
        #expect(!pair.occupied && pair.boundProfile == next)
        #expect(throws: Failure.identity) { try pair.checkpoint(profile: profile) }
        #expect(pair.left.dialogue.exchanges.isEmpty && pair.right.dialogue.draft.isEmpty)
    }

    @Test func archiveLimitsAndSchemaAreFailClosed() async throws {
        let pair = localPair(), scope = UUID()
        try pair.bindProfile(scope, archive: nil)
        for i in 0..<25 { try await send(pair.left, "Синтетическая реплика \(i)") }
        let checkpoint = try pair.checkpoint(profile: scope)
        #expect(checkpoint.archive.left.sessions.first?.rows.count == 20)
        #expect(checkpoint.omitted == 5)
        let data = try JSONEncoder().encode(checkpoint.archive)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String:Any])
        object["format"] = 99
        let damaged = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: Failure.storage) { try JSONDecoder().decode(WorkPairArchive.self, from: damaged) }
    }

    @Test func cloudHistoryStaysLockedUntilSameCredentialAndFreshConsent() async throws {
        var transports: [ArchiveGeminiRecorder] = []
        func makePair() -> DualChatPair {
            DualChatPair(factory: { model in
                if model.isCloud {
                    let chosen: GeminiProbe.Model = model == .geminiLite ? .lite : .flash
                    let transport = ArchiveGeminiRecorder(chosen); transports.append(transport)
                    let provider = GeminiChatProvider(probe: GeminiProbe(http: transport))
                    provider.choose(chosen)
                    return provider
                }
                return ArchiveLocalRecorder(model.rawValue)
            })
        }
        let proof = Data(repeating: 1, count: 32), other = Data(repeating: 2, count: 32)
        let original = makePair(), originalScope = UUID()
        try original.bindProfile(originalScope, archive: nil)
        try original.configureGemini(.init(profile: originalScope, key: "fixture-credential", proof: proof))
        original.allowGeminiFree(true)
        try await send(original.right, "Синтетический облачный маркер CLOUD_111")
        original.right.dialogue.draft = "Сохранённый облачный черновик"
        try await send(original.left, "Локальный независимый маркер LOCAL_222")
        let snapshot = try codec(original.checkpoint(profile: originalScope).archive)
        #expect(snapshot.cloudBinding == proof && snapshot.cloudCount == 1)
        #expect(!String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self).contains("fixture-credential"))

        let countBefore = transports.reduce(0) { $0 + $1.requests.count }
        let reopened = makePair(), scope = UUID()
        try reopened.bindProfile(scope, archive: snapshot)
        #expect(reopened.hasDeferredCloudHistory && !reopened.hasGeminiKey)
        #expect(reopened.right.dialogue.transcript.isEmpty && reopened.right.dialogue.draft.isEmpty)
        #expect(reopened.left.dialogue.transcript.contains("LOCAL_222"))
        #expect(throws: Failure.identity) { try reopened.configureGemini(.init(profile: scope, key: "different-fixture-key", proof: other)) }
        #expect(reopened.hasDeferredCloudHistory && !reopened.hasGeminiKey)
        #expect(transports.reduce(0) { $0 + $1.requests.count } == countBefore)
        let carried = try reopened.checkpoint(profile: scope).archive
        #expect(carried.cloudBinding == proof && carried.right.sessions == snapshot.right.sessions)
        let answer = try #require(reopened.left.dialogue.exchanges.last)
        #expect(throws: DualChatPair.TransferIssue.lockedHistory) { try reopened.transfer(from: reopened.left, answerID: answer.id) }

        #expect(throws: Failure.identity) { try reopened.configureGemini(.init(profile: originalScope, key: "fixture-credential", proof: proof)) }
        try reopened.configureGemini(.init(profile: scope, key: "fixture-credential", proof: proof))
        #expect(!reopened.hasDeferredCloudHistory && reopened.hasGeminiKey && !reopened.geminiConfirmed)
        #expect(reopened.right.dialogue.transcript.contains("CLOUD_111"))
        #expect(reopened.right.dialogue.draft == "Сохранённый облачный черновик")
        #expect(throws: Failure.geminiBudget) { try reopened.right.send() }
        #expect(transports.reduce(0) { $0 + $1.requests.count } == countBefore)
        reopened.allowGeminiFree(true)
        try await send(reopened.right, "Продолжи синтетический анализ")
        let request = try #require(transports.compactMap { $0.requests.last }.last)
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(body.contains("CLOUD_111") && !body.contains("LOCAL_222"))
        #expect(transports.reduce(0) { $0 + $1.requests.count } == countBefore + 1)
        let noCloud = try reopened.checkpoint(profile: scope, excludingCloud: true).archive
        #expect(noCloud.cloudCount == 0 && noCloud.cloudBinding == nil && noCloud.left.sessions.count == 1)
    }

    @Test func localOlderTopicRecallKeepsRecentPairsAndExcludesProtectedReply() async throws {
        let pair = localPair(), profile = UUID()
        try pair.bindProfile(profile, archive: nil)
        try await send(pair.left, "В начале теста кварцолит MARKER_OLD")
        for i in 0..<7 { try await send(pair.left, "Другой синтетический вопрос \(i)") }
        pair.left.dialogue.localReply("Внутренний запрос", "Кварцолит ЗАЩИЩЁННЫЙ_МАРКЕР")
        pair.left.dialogue.draft = "Напомни кварцолит в самом начале"
        let context = pair.left.dialogue.ordinaryContext()
        #expect(context.count <= 8 && context.contains { $0.content.contains("MARKER_OLD") })
        #expect(context.contains { $0.content.contains("вопрос 6") })
        #expect(context.contains { $0.content.contains("вопрос 5") })
        #expect(!context.contains { $0.content.contains("ЗАЩИЩЁННЫЙ_МАРКЕР") })
        #expect(pair.left.dialogue.ordinaryContext(localReservedBytes: 5000).isEmpty)
        try await send(pair.left, "Напомни кварцолит в самом начале")
        let sent = try #require(try recorder(pair.left).captured.last)
        #expect(sent.contains { $0.content.contains("MARKER_OLD") })
        #expect(!sent.contains { $0.content.contains("ЗАЩИЩЁННЫЙ_МАРКЕР") })
    }
}
