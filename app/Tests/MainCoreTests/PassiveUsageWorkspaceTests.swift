import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor PassiveUsageOfflineServer: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

@MainActor struct PassiveUsageWorkspaceTests {
    @Test func encryptedSidecarMergesCurrentWritersAndRejectsStaleReplica() throws {
        let root = URL.temporaryDirectory.appendingPathComponent("main-passive-usage-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = ProfileKeys(), server = PassiveUsageOfflineServer()
        let a = try Workspace(directory: root, keys: keys, server: server)
        let b = try Workspace(directory: root, keys: keys, server: server)
        let now = Date()
        func record(_ space: Workspace) throws {
            try space.recordPassiveUsage(scope: space.navigationIdentity, confidential: false, provider: .gemini,
                contour: .personal, module: .chat, completion: .completed, sample: .init(totalTokens: 42),
                started: now, settled: now)
        }
        #expect(throws: DomainError.forbidden) {
            try a.recordPassiveUsage(scope: UUID(), confidential: false, provider: .gemini,
                contour: .personal, module: .chat, completion: .completed,
                sample: .init(totalTokens: 900), started: now, settled: now)
        }
        #expect(throws: DomainError.forbidden) {
            try a.recordPassiveUsage(scope: a.navigationIdentity, confidential: true, provider: .gemini,
                contour: .personal, module: .chat, completion: .completed,
                sample: .init(totalTokens: 900), started: now, settled: now)
        }
        try record(a)
        try record(b)
        let reopened = try Workspace(directory: root, keys: keys, server: server)
        let rows = try reopened.passiveUsageSnapshot(confidential: false).summaries(at: now)
        #expect(rows.first?.totals.attempted == 2 && rows.first?.totals.totalTokens == 84)
        #expect(rows.first?.totals.unknownCost == 2)
        #expect(rows.first?.totals.unknownInput == 2)
        let sealed = try Data(contentsOf: root.appendingPathComponent("provider-usage.sealed"))
        #expect(!String(decoding: sealed, as: UTF8.self).contains("gemini"))
        #expect(throws: DomainError.self) { _ = try reopened.passiveUsageSnapshot(confidential: true) }
        try reopened.setModelBudgetPolicy(.personal, contour: .personal)
        #expect(throws: DomainError.self) { try record(a) }
        #expect(throws: DomainError.self) { _ = try b.passiveUsageSnapshot(confidential: false) }
        let current = try Workspace(directory: root, keys: keys, server: server)
        #expect(try current.passiveUsageSnapshot(confidential: false).summaries(at: now).first?.totals.attempted == 2)
        let file = root.appendingPathComponent("provider-usage.sealed")
        let damaged = Data("invalid synthetic envelope".utf8)
        try ProtectedFiles.write(damaged, to: file)
        #expect(throws: (any Error).self) { _ = try current.passiveUsageSnapshot(confidential: false) }
        #expect(throws: (any Error).self) { try record(current) }
        #expect(try Data(contentsOf: file) == damaged)
    }
}
