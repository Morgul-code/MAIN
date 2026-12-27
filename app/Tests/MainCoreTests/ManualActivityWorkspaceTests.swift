import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor ManualActivityOffline: ServerConnection {
    private var calls = 0
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { calls += 1; throw DomainError.unavailable }
    func count() -> Int { calls }
}
@MainActor struct ManualActivityWorkspaceTests {
    @Test func savesOnlyExplicitLatestCoarseDigestRestartsAndRespectsGrant() async throws {
        let dir = URL.temporaryDirectory.appendingPathComponent("main-manual-activity-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let keys = ProfileKeys(), server = ManualActivityOffline(), now = Date()
        let space = try Workspace(directory: dir, keys: keys, server: server)
        let blank = try await space.savedManualActivity(confidential: false)
        #expect(blank == nil)
        let first = try #require(WorkActivityDigest(buckets: [.init(category: .study, minutes: 3)]))
        let firstID = UUID()
        try await space.saveManualActivity(first, session: firstID, capturedAt: now, confidential: false, now: now)
        try await space.saveManualActivity(first, session: firstID, capturedAt: now, confidential: false, now: now)
        let reopened = try Workspace(directory: dir, keys: keys, server: server)
        let saved = try await reopened.savedManualActivity(confidential: false)
        #expect(saved?.digest == first)
        let second = try #require(WorkActivityDigest(buckets: [.init(category: .development, minutes: 5)]))
        let later = now.addingTimeInterval(60)
        try await reopened.saveManualActivity(second, session: UUID(), capturedAt: later, confidential: false, now: later)
        let latest = try await reopened.savedManualActivity(confidential: false)
        #expect(latest?.digest == second)
        let raw = try Data(contentsOf: dir.appendingPathComponent("observation-v1.bin"))
        #expect(raw.range(of: Data("development".utf8)) == nil)
        var denied = Grants(); denied.blockedContext = [.routine]
        try reopened.allow(denied)
        await #expect(throws: ObservationIssue.denied) { _ = try await reopened.savedManualActivity(confidential: false) }
        await #expect(throws: ObservationIssue.denied) {
            try await reopened.saveManualActivity(first, session: UUID(), capturedAt: later, confidential: false, now: later)
        }
        try await reopened.clearManualActivity(confidential: false)
        try reopened.allow(Grants())
        let cleared = try await reopened.savedManualActivity(confidential: false)
        #expect(cleared == nil)
        #expect(await server.count() == 0)
    }
}
