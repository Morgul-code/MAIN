import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor AgentMemoryOfflineServer: ServerConnection {
    private var calls = 0
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response {
        calls += 1
        throw DomainError.unavailable
    }
    func count() -> Int { calls }
}

@MainActor struct AgentMemoryWorkspaceTests {
    private func localRecord(_ text: String, space: Workspace, at now: Date,
                             category: MemoryCategory = .projects) async throws -> Record {
        var draft = Draft(text)
        draft.sensitivity = .device; draft.category = category; draft.observed = now
        let card = try space.propose(Mutation(.remember, data: draft), now: now)
        let result = try await space.confirm(card, now: now)
        #expect(result == .device)
        return try #require(space.record(card.operation.target))
    }

    @Test func serviceReadGrantPersistsOnlyInItsProfileAndCanBeRevoked() async throws {
        let directory = URL.temporaryDirectory.appendingPathComponent("main-agent-service-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = ProfileKeys(), server = AgentMemoryOfflineServer()
        let path = directory.appendingPathComponent("owner")
        let space = try Workspace(directory: path, keys: keys, server: server)
        let grant = try #require(AgentServiceStoredGrant(source: .gmail, binding: String(repeating: "a", count: 64)))
        #expect(space.agentServiceReadGrants.isEmpty)
        #expect(space.agentChatServiceAnalysisGrants.isEmpty)
        #expect(throws: AgentServiceReadIssue.permission) { try space.setAgentChatServiceAnalysis(.gmail, enabled: true) }
        #expect(throws: AgentServiceReadIssue.disabled) { try space.setAgentServiceReadGrant(.todoist, grant: grant) }
        try space.setAgentServiceReadGrant(.gmail, grant: grant)
        #expect(space.agentServiceReadGrants == [grant])
        #expect(space.agentChatServiceAnalysisGrants.isEmpty)
        try space.setAgentChatServiceAnalysis(.gmail, enabled: true)
        #expect(space.agentChatServiceAnalysisGrants == [grant])
        let restarted = try Workspace(directory: path, keys: keys, server: server)
        #expect(restarted.agentServiceReadGrants == [grant])
        #expect(restarted.agentChatServiceAnalysisGrants == [grant])
        let other = try Workspace(directory: directory.appendingPathComponent("other"), keys: ProfileKeys(), server: server)
        #expect(other.agentServiceReadGrants.isEmpty && other.agentChatServiceAnalysisGrants.isEmpty)
        let bytes = try Data(contentsOf: path.appendingPathComponent("replica.sealed"))
        #expect(bytes.range(of: Data(grant.binding.utf8)) == nil)
        try restarted.setAgentServiceReadGrant(.gmail, grant: nil)
        let reopened = try Workspace(directory: path, keys: keys, server: server)
        #expect(reopened.agentServiceReadGrants.isEmpty && reopened.agentChatServiceAnalysisGrants.isEmpty)
        try reopened.setAgentServiceReadGrant(.gmail, grant: grant)
        #expect(reopened.agentChatServiceAnalysisGrants.isEmpty)
        #expect(await server.count() == 0)
    }

    @Test func oneTimeReadIsBoundToMissionAndCannotReusePreview() async throws {
        let directory = URL.temporaryDirectory.appendingPathComponent("main-agent-memory-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = ProfileKeys(), server = AgentMemoryOfflineServer()
        let space = try Workspace(directory: directory, keys: keys, server: server)
        let now = Date(), request = UUID(), goal = "План дизайна керамики"
        let record = try await localRecord("Дизайн керамики синий", space: space, at: now)
        let query = try AgentMemoryTool.Query(requestID: request, goal: goal, words: "дизайн керамики")
        let preview = try space.agentMemorySearch(query, confidential: false, now: now.addingTimeInterval(1))
        let card = try #require(preview.results.cards.first)
        #expect(card.id == record.id && card.revision == record.revision)
        #expect(!space.agentMemoryStanding)
        #expect(throws: AgentMemoryTool.Issue.consent) {
            _ = try space.prepareAgentMemoryRead(preview, selected: [card.selection], consent: .standing,
                requestID: request, goal: goal, confidential: false, now: now.addingTimeInterval(2))
        }
        let read = try space.prepareAgentMemoryRead(preview, selected: [card.selection], consent: .oneTimeConfirmed,
                requestID: request, goal: goal, confidential: false, now: now.addingTimeInterval(2))
        #expect(read.lines.count == 1 && read.lines[0].contains("Дизайн керамики синий"))
        #expect(space.isAgentMemoryReadCurrent(read, requestID: request, goal: goal, confidential: false, now: now.addingTimeInterval(3)))
        #expect(!space.isAgentMemoryReadCurrent(read, requestID: request, goal: goal + " другая цель", confidential: false, now: now.addingTimeInterval(3)))
        #expect(!space.isAgentMemoryReadCurrent(read, requestID: UUID(), goal: goal, confidential: false, now: now.addingTimeInterval(3)))
        #expect(!space.isAgentMemoryReadCurrent(read, requestID: request, goal: goal, confidential: true, now: now.addingTimeInterval(3)))
        #expect(!space.isAgentMemoryReadCurrent(read, requestID: request, goal: goal, confidential: false, now: now.addingTimeInterval(125)))
        #expect(space.consumeAgentMemoryDispatch(read, requestID: request, goal: goal, confidential: false, now: now.addingTimeInterval(3)))
        #expect(!space.consumeAgentMemoryDispatch(read, requestID: request, goal: goal, confidential: false, now: now.addingTimeInterval(3)))
        #expect(space.isAgentMemoryReadCurrent(read, requestID: request, goal: goal, confidential: false, now: now.addingTimeInterval(3)))
        space.finishAgentMemoryRead(read)
        #expect(!space.isAgentMemoryReadCurrent(read, requestID: request, goal: goal, confidential: false, now: now.addingTimeInterval(4)))
        #expect(throws: AgentMemoryTool.Issue.alreadyUsed) {
            _ = try space.prepareAgentMemoryRead(preview, selected: [card.selection], consent: .oneTimeConfirmed,
                requestID: request, goal: goal, confidential: false, now: now.addingTimeInterval(4))
        }
        #expect(await server.count() == 0)
    }

    @Test func standingPreferenceIsLocalEncryptedAndRevocationInvalidatesEverything() async throws {
        let directory = URL.temporaryDirectory.appendingPathComponent("main-agent-memory-standing-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = ProfileKeys(), server = AgentMemoryOfflineServer()
        let path = directory.appendingPathComponent("owner")
        let space = try Workspace(directory: path, keys: keys, server: server)
        let now = Date(), request = UUID(), goal = "План дизайна керамики"
        _ = try await localRecord("Дизайн керамики синий", space: space, at: now)
        try space.setAgentMemoryStanding(true)
        let query = try AgentMemoryTool.Query(requestID: request, goal: goal, words: "дизайн керамики")
        let preview = try space.agentMemorySearch(query, confidential: false, now: now.addingTimeInterval(1))
        let card = try #require(preview.results.cards.first)
        let read = try space.prepareAgentMemoryRead(preview, selected: [card.selection], consent: .standing,
                requestID: request, goal: goal, confidential: false, now: now.addingTimeInterval(2))
        #expect(space.isAgentMemoryReadCurrent(read, requestID: request, goal: goal, confidential: false, now: now.addingTimeInterval(3)))
        let restarted = try Workspace(directory: path, keys: keys, server: server)
        #expect(restarted.agentMemoryStanding)
        #expect(!restarted.isAgentMemoryPreviewCurrent(preview, requestID: request, goal: goal, confidential: false))
        #expect(!restarted.isAgentMemoryReadCurrent(read, requestID: request, goal: goal, confidential: false))
        let other = try Workspace(directory: directory.appendingPathComponent("other"), keys: ProfileKeys(), server: server)
        #expect(!other.agentMemoryStanding)
        let bytes = try Data(contentsOf: path.appendingPathComponent("replica.sealed"))
        #expect(bytes.range(of: Data("agentMemoryStanding".utf8)) == nil)
        #expect(bytes.range(of: Data("Дизайн керамики синий".utf8)) == nil)
        try space.setAgentMemoryStanding(false)
        #expect(!space.isAgentMemoryReadCurrent(read, requestID: request, goal: goal, confidential: false, now: now.addingTimeInterval(4)))
        #expect(await server.count() == 0)
    }

    @Test func queueGrantRevocationAndChangedRevisionAreRevalidated() async throws {
        let directory = URL.temporaryDirectory.appendingPathComponent("main-agent-memory-grants-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = ProfileKeys(), server = AgentMemoryOfflineServer()
        let space = try Workspace(directory: directory, keys: keys, server: server)
        let now = Date(), request = UUID(), goal = "План дизайна керамики"
        let original = try await localRecord("Дизайн керамики синий", space: space, at: now)
        var pending = Draft("Дизайн керамики НЕ ПОКАЗЫВАТЬ"); pending.observed = now
        let card = try space.propose(Mutation(.remember, data: pending), now: now)
        #expect(try await space.confirm(card, now: now) == .queued)
        let query = try AgentMemoryTool.Query(requestID: request, goal: goal, words: "дизайн керамики")
        let preview = try space.agentMemorySearch(query, confidential: false, now: now.addingTimeInterval(1))
        #expect(preview.results.cards.map(\.id) == [original.id])
        let first = try #require(preview.results.cards.first)
        let read = try space.prepareAgentMemoryRead(preview, selected: [first.selection], consent: .oneTimeConfirmed,
                requestID: request, goal: goal, confidential: false, now: now.addingTimeInterval(1))
        var changed = try #require(original.current)
        changed.text = "Дизайн керамики зелёный"
        let revision = try space.propose(Mutation(.revise, data: changed, existing: original), now: now.addingTimeInterval(2))
        _ = try await space.confirm(revision, now: now.addingTimeInterval(2))
        #expect(!space.isAgentMemoryReadCurrent(read, requestID: request, goal: goal, confidential: false, now: now.addingTimeInterval(3)))
        let newPreview = try space.agentMemorySearch(query, confidential: false, now: now.addingTimeInterval(3))
        #expect(newPreview.results.cards.first?.revision == original.revision + 1)
        var limited = Grants(); limited.blockedContext = [.projects]
        try space.allow(limited)
        #expect(!space.isAgentMemoryPreviewCurrent(newPreview, requestID: request, goal: goal, confidential: false, now: now.addingTimeInterval(4)))
        #expect(try space.agentMemorySearch(query, confidential: false, now: now.addingTimeInterval(4)).results.cards.isEmpty)
        #expect(await server.count() == 0)
    }
}
