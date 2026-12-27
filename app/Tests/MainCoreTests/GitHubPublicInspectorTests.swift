import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class GitHubMockFeed {
    var replies: [GitHubPublicReply]
    var requests: [URLRequest] = []
    init(_ replies: [GitHubPublicReply]) { self.replies = replies }
    func fetch(_ request: URLRequest) async throws -> GitHubPublicReply {
        requests.append(request)
        guard !replies.isEmpty else { throw GitHubInspectorIssue.unavailable }
        return replies.removeFirst()
    }
}
@MainActor struct GitHubPublicInspectorTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func repo(privateRepo: Bool = false, name: String = "fixture/atlas", issues: Bool = true) throws -> GitHubPublicReply {
        .init(status: 200, body: try JSONSerialization.data(withJSONObject: [
            "id": 42, "full_name": name, "private": privateRepo, "visibility": privateRepo ? "private" : "public",
            "archived": false, "has_issues": issues, "stargazers_count": 8, "open_issues_count": 3,
            "updated_at": "2026-01-02T10:00:00Z", "pushed_at": "2026-01-02T11:00:00Z",
            "description": "ignored fixture body"
        ]))
    }
    private func row(number: Int, pr: Bool = false, draft: Bool = false) -> [String: Any] {
        var row: [String: Any] = ["number": number, "title": "fixture\u{202e} title\n", "state": "open",
                                    "updated_at": "2026-01-02T12:00:00Z", "body": "must not survive",
                                    "user": ["id": 555, "login": "ignored-author"], "draft": draft]
        if pr { row["pull_request"] = ["url": "https://invalid.example/ignored"] }
        return row
    }
    private func page(_ rows: [[String: Any]], partial: Bool = false) throws -> GitHubPublicReply {
        .init(status: 200, body: try JSONSerialization.data(withJSONObject: rows), nextPage: partial)
    }

    @Test func rejectsURLsTraversalAndCredentials() throws {
        for value in ["https://github.com/a/b", "a/..", "a/.", "a/b.git", "a/b?x=1", "a/%2F", "a/b/c",
                      "a@b/c", "-a/b", "a--b/c", "а/b", "a/b\\c", "a/b#fragment"] {
            #expect(GitHubPublicRepository(value) == nil)
        }
        let repo = try #require(GitHubPublicRepository("Owner/Repo_Name.1"))
        #expect(repo.fullName == "owner/repo_name.1")
        var request = try GitHubPublicRoute.issues.request(for: repo)
        #expect(GitHubPublicRoute.permits(request))
        request.setValue("invalid", forHTTPHeaderField: "Authorization")
        #expect(!GitHubPublicRoute.permits(request))
        request = URLRequest(url: URL(string: "https://invalid.example/repos/owner/repo_name.1")!)
        request.httpMethod = "GET"
        #expect(!GitHubPublicRoute.permits(request))
    }

    @Test func boundedPublicMetadataDeduplicatesPRAndSanitizesTitles() async throws {
        let mock = try GitHubMockFeed([repo(), page([row(number: 1), row(number: 2, pr: true)], partial: true),
                                      page([row(number: 2, draft: true)])])
        let reader = GitHubPublicInspector(fetch: mock.fetch, clock: { self.now })
        let snapshot = try await reader.inspect(try #require(GitHubPublicRepository("fixture/atlas")))
        #expect(mock.requests.count == 3 && mock.requests.allSatisfy(GitHubPublicRoute.permits))
        #expect(mock.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
        #expect(snapshot.rows.count == 2 && snapshot.partial)
        #expect(snapshot.rows.filter { $0.kind == .pullRequest }.first?.draft == true)
        #expect(snapshot.rows.allSatisfy { !$0.title.contains("\u{202e}") && !$0.title.contains("\n") })
        #expect(snapshot.openIssueAndPRCount == 3 && snapshot.fresh(now: now))
    }

    @Test func privateOrUnexpectedCanonicalNameStopsBeforeListRequests() async throws {
        for first in [try repo(privateRepo: true), try repo(name: "different/atlas")] {
            let mock = GitHubMockFeed([first])
            let reader = GitHubPublicInspector(fetch: mock.fetch, clock: { self.now })
            let target = try #require(GitHubPublicRepository("fixture/atlas"))
            await #expect(throws: GitHubInspectorIssue.notPublic) { _ = try await reader.inspect(target) }
            #expect(mock.requests.count == 1)
        }
    }

    @Test func rateLimitAndMalformedReplyNeverRetryOrPublishPartial() async throws {
        let limit = now.addingTimeInterval(120)
        let mock = try GitHubMockFeed([repo(), .init(status: 429, body: Data(), remaining: 0, resetAt: limit)])
        let reader = GitHubPublicInspector(fetch: mock.fetch, clock: { self.now })
        let target = try #require(GitHubPublicRepository("fixture/atlas"))
        await #expect(throws: GitHubInspectorIssue.rateLimited(limit)) { _ = try await reader.inspect(target) }
        #expect(mock.requests.count == 2)
        await #expect(throws: GitHubInspectorIssue.rateLimited(limit)) { _ = try await reader.inspect(target) }
        #expect(mock.requests.count == 2)
        let invalid = try GitHubMockFeed([repo(), page([row(number: 1), row(number: 1)])])
        let malformed = GitHubPublicInspector(fetch: invalid.fetch, clock: { self.now })
        await #expect(throws: GitHubInspectorIssue.malformed) { _ = try await malformed.inspect(target) }
        #expect(invalid.requests.count == 2)
    }

    @Test func disabledIssuesSkipsItsEndpointAndOversizeFailsClosed() async throws {
        let mock = try GitHubMockFeed([repo(issues: false), page([])])
        let reader = GitHubPublicInspector(fetch: mock.fetch, clock: { self.now })
        let target = try #require(GitHubPublicRepository("fixture/atlas"))
        let snapshot = try await reader.inspect(target)
        #expect(!snapshot.hasIssues && mock.requests.count == 2)
        #expect(mock.requests.last?.url?.path.hasSuffix("/pulls") == true)
        let huge = GitHubMockFeed([.init(status: 200, body: Data(repeating: 0, count: GitHubPublicRoute.maximumResponseBytes + 1))])
        let limited = GitHubPublicInspector(fetch: huge.fetch, clock: { self.now })
        await #expect(throws: GitHubInspectorIssue.tooLarge) { _ = try await limited.inspect(target) }
        #expect(huge.requests.count == 1)
    }
}
