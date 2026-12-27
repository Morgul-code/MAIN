import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor GitHubObservationNoNetwork: ServerConnection {
    private var calls = 0
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { calls += 1; throw DomainError.unavailable }
    func count() -> Int { calls }
}
@MainActor struct GitHubObservationWorkspaceTests {
    private func snapshot(_ name: String, fetched: Date, changed: Bool = false) throws -> GitHubPublicSnapshot {
        .init(repository: try #require(GitHubPublicRepository(name)), archived: false, hasIssues: true, stars: 2,
              openIssueAndPRCount: 1, updatedAt: fetched.addingTimeInterval(-120), pushedAt: nil,
              rows: [.init(kind: .pullRequest, number: 12345, title: "fixture-private-title",
                           state: changed ? .closed : .open, updatedAt: fetched.addingTimeInterval(-60), draft: false)],
              partial: false, fetched: fetched, repositoryID: 45678)
    }
    @Test func separateGrantOpaqueIDsRestartAndRepositoryReplacement() async throws {
        let dir = URL.temporaryDirectory.appendingPathComponent("main-github-observation-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let keys = ProfileKeys(), server = GitHubObservationNoNetwork(), now = Date()
        let space = try Workspace(directory: dir, keys: keys, server: server)
        let first = try snapshot("fixture/atlas", fetched: now)
        await #expect(throws: ObservationIssue.denied) {
            _ = try await space.refreshGitHubObservation(first, confidential: false, now: now)
        }
        try await space.enableGitHubObservation(first, confidential: false, now: now)
        let receipt = try await space.refreshGitHubObservation(first, confidential: false, now: now)
        #expect(receipt.accepted == 2)
        let page = try await space.githubObservationPage(first, confidential: false, now: now)
        #expect(page.pending.count == 2)
        let rawEvent = String(decoding: try JSONEncoder().encode(page.entries.map(\.event)), as: UTF8.self)
        #expect(!rawEvent.contains("fixture") && !rawEvent.contains("\"number\":") && !rawEvent.contains("\"repositoryID\":"))
        try await space.acknowledgeGitHubObservation(Set(page.pending.map { $0.event.id }), page: page, snapshot: first,
                                                      confidential: false, now: now)
        let restarted = try Workspace(directory: dir, keys: keys, server: server)
        let reopened = try await restarted.githubObservationPage(first, confidential: false, now: now)
        #expect(reopened.pending.isEmpty && reopened.entries.count == 2)
        let duplicate = try await restarted.refreshGitHubObservation(first, confidential: false, now: now)
        #expect(duplicate.duplicates == 2 && duplicate.pending == 0)
        let other = try snapshot("fixture/other", fetched: now)
        await #expect(throws: ObservationIssue.denied) {
            _ = try await restarted.refreshGitHubObservation(other, confidential: false, now: now)
        }
        try await restarted.enableGitHubObservation(other, confidential: false, now: now)
        let hidden = try await restarted.githubObservationPage(first, confidential: false, now: now)
        #expect(hidden.entries.isEmpty && hidden.status.health == .disabled)
        try await restarted.disableGitHubObservation(confidential: false)
        let cleared = try await restarted.githubObservationPage(other, confidential: false, now: now)
        #expect(cleared.status.health == .disabled)
        #expect(await server.count() == 0)
    }
}
