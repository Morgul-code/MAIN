import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Public, read-only inspector. No authentication or arbitrary URL can be
/// supplied. The user enters an owner/repository identifier and explicitly
/// initiates at most three fixed GET requests. No retries/pagination.
package struct GitHubPublicRepository: Equatable, Hashable, Sendable {
    package let owner: String
    package let name: String
    package var fullName: String { owner + "/" + name }

    package init?(_ input: String) {
        let parts = input.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let owner = String(parts[0]), repo = String(parts[1])
        func alnum(_ c: UInt8) -> Bool { (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) }
        guard (1...39).contains(owner.utf8.count), owner.utf8.allSatisfy({ alnum($0) || $0 == 45 }),
              !owner.hasPrefix("-"), !owner.hasSuffix("-"), !owner.contains("--"),
              (1...100).contains(repo.utf8.count), repo.utf8.allSatisfy({ alnum($0) || [45, 46, 95].contains($0) }),
              repo != ".", repo != "..", !repo.lowercased().hasSuffix(".git") else { return nil }
        self.owner = owner.lowercased(); name = repo.lowercased()
    }
}

package enum GitHubInspectorIssue: Error, Equatable, LocalizedError, Sendable {
    case invalidRepository, forbidden, notPublic, busy, malformed, tooLarge, unavailable, rateLimited(Date?)
    package var errorDescription: String? {
        switch self {
        case .invalidRepository: "Введите публичный репозиторий в формате owner/repository."
        case .forbidden: "GitHub отклонил запрос. Доступ к закрытым репозиториям не поддерживается."
        case .notPublic: "Не найден доступный публичный репозиторий с этим именем."
        case .busy: "Запрос уже выполняется."
        case .malformed: "Неподдерживаемый ответ GitHub; снимок не заменён."
        case .tooLarge: "Ответ GitHub превышает допустимый размер; снимок не заменён."
        case .unavailable: "Не удалось получить публичные данные GitHub. Автоматического повтора нет."
        case .rateLimited(let resume): "GitHub ограничил запросы. Автоматического повтора нет." +
            (resume.map { " Не ранее " + $0.formatted(date: .abbreviated, time: .shortened) + "." } ?? "")
        }
    }
}

package struct GitHubPublicRow: Identifiable, Equatable, Sendable {
    package enum Kind: String, Sendable { case issue, pullRequest }
    package enum State: String, Codable, Sendable { case open, closed }
    package let kind: Kind
    package let number: Int
    package let title: String
    package let state: State
    package let updatedAt: Date
    package let draft: Bool?
    package var id: String { kind.rawValue + "/" + String(number) }
}

package struct GitHubPublicSnapshot: Equatable, Sendable {
    package let repository: GitHubPublicRepository
    package let archived: Bool
    package let hasIssues: Bool
    package let stars: Int
    /// GitHub includes pull requests in its open_issues_count.
    package let openIssueAndPRCount: Int
    package let updatedAt: Date
    package let pushedAt: Date?
    package let rows: [GitHubPublicRow]
    package let partial: Bool
    package let fetched: Date
    // Internal identity only; never shown to the model, persisted raw or logged.
    let repositoryID: Int
    package func fresh(now: Date) -> Bool {
        let age = now.timeIntervalSince(fetched)
        return age.isFinite && age >= 0 && age < 300
    }
}

enum GitHubPublicRoute: String, CaseIterable {
    case repository = "", issues = "/issues", pulls = "/pulls"
    static let pageSize = 20
    static let maximumResponseBytes = 2_000_000
    static let version = "2026-03-10"

    func request(for repo: GitHubPublicRepository) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = "https"; components.host = "api.github.com"
        components.path = "/repos/" + repo.fullName + rawValue
        if self != .repository {
            components.queryItems = [URLQueryItem(name: "state", value: "all"),
                .init(name: "sort", value: "updated"), .init(name: "direction", value: "desc"),
                .init(name: "per_page", value: String(Self.pageSize)), .init(name: "page", value: "1")]
        }
        guard let url = components.url else { throw GitHubInspectorIssue.invalidRepository }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(Self.version, forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("MAIN-Public-Inspector", forHTTPHeaderField: "User-Agent")
        return request
    }
    /// Validate again at the actual transport boundary. Reject credentials,
    /// extra query items, other routes, encoded paths and all redirects.
    static func permits(_ request: URLRequest) -> Bool {
        guard let url = request.url, url.scheme == "https", url.host == "api.github.com",
              url.port == nil, url.user == nil, url.password == nil, url.fragment == nil,
              request.httpMethod == "GET", request.httpBody == nil, request.httpBodyStream == nil,
              request.value(forHTTPHeaderField: "Authorization") == nil,
              request.value(forHTTPHeaderField: "Cookie") == nil else { return false }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true)
        guard (3...4).contains(parts.count), parts[0] == "repos",
              let repo = GitHubPublicRepository(String(parts[1]) + "/" + String(parts[2])) else { return false }
        let route = parts.count == 3 ? Self.repository : Self(rawValue: "/" + String(parts[3]))
        guard let route, let expected = try? route.request(for: repo), expected.url == url else { return false }
        return true
    }
}

struct GitHubPublicReply: Sendable {
    let status: Int
    let body: Data
    var nextPage = false
    var remaining: Int?
    var resetAt: Date?
    var retryAfter: TimeInterval?
}

@MainActor package final class GitHubPublicInspector {
    typealias Fetch = @MainActor (URLRequest) async throws -> GitHubPublicReply
    private let fetch: Fetch
    private let clock: @MainActor () -> Date
    private var running = false
    package private(set) var blockedUntil: Date?

    init(fetch: @escaping Fetch, clock: @escaping @MainActor () -> Date = { .now }) {
        self.fetch = fetch; self.clock = clock
    }
    private struct Repository: Decodable {
        let id: Int
        let full_name: String
        let `private`: Bool
        let visibility: String?
        let archived: Bool
        let has_issues: Bool
        let stargazers_count: Int
        let open_issues_count: Int
        let updated_at: Date
        let pushed_at: Date?
    }
    private struct Row: Decodable {
        struct PRMarker: Decodable {}
        let number: Int
        let title: String
        let state: GitHubPublicRow.State
        let updated_at: Date
        let pull_request: PRMarker?
        let draft: Bool?
    }
    private func cleanTitle(_ raw: String) -> String {
        let scalars = raw.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) &&
            !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value)
        }
        let text = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "Без названия" : String(text.prefix(160))
    }
    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        guard let value = try? decoder.decode(type, from: data) else { throw GitHubInspectorIssue.malformed }
        return value
    }
    private func validDate(_ date: Date, now: Date) -> Bool {
        let time = date.timeIntervalSince1970
        return time.isFinite && time >= 0 && date <= now.addingTimeInterval(300)
    }
    private func read(_ route: GitHubPublicRoute, repo: GitHubPublicRepository) async throws -> GitHubPublicReply {
        try Task.checkCancellation()
        let now = clock()
        if let blockedUntil, blockedUntil > now { throw GitHubInspectorIssue.rateLimited(blockedUntil) }
        let request = try route.request(for: repo)
        guard GitHubPublicRoute.permits(request) else { throw GitHubInspectorIssue.invalidRepository }
        let reply: GitHubPublicReply
        do { reply = try await fetch(request) }
        catch is CancellationError { throw CancellationError() }
        catch let issue as GitHubInspectorIssue { throw issue }
        catch { throw GitHubInspectorIssue.unavailable }
        try Task.checkCancellation()
        let receivedAt = clock()
        if reply.status == 429 || reply.remaining == 0 || (reply.status == 403 && reply.retryAfter != nil) {
            let fromReset = reply.resetAt.flatMap { $0 > receivedAt ? $0 : nil }
            let fromRetry = reply.retryAfter.flatMap { $0.isFinite && $0 >= 0 ? receivedAt.addingTimeInterval($0) : nil }
            blockedUntil = [fromReset, fromRetry].compactMap { $0 }.max() ?? receivedAt.addingTimeInterval(60)
            if reply.status != 200 { throw GitHubInspectorIssue.rateLimited(blockedUntil) }
        }
        guard reply.status == 200 else {
            if reply.status == 404 { throw GitHubInspectorIssue.notPublic }
            if [401, 403, 451].contains(reply.status) { throw GitHubInspectorIssue.forbidden }
            throw GitHubInspectorIssue.unavailable
        }
        guard reply.body.count <= GitHubPublicRoute.maximumResponseBytes else { throw GitHubInspectorIssue.tooLarge }
        return reply
    }

    /// The caller must pass the owner-entered validated identifier from an
    /// explicit button. The response is a transient bounded snapshot only.
    package func inspect(_ repo: GitHubPublicRepository) async throws -> GitHubPublicSnapshot {
        guard !running else { throw GitHubInspectorIssue.busy }
        running = true; defer { running = false }
        let first = try await read(.repository, repo: repo)
        let item = try decode(Repository.self, first.body)
        guard !item.private, item.visibility == nil || item.visibility == "public",
              item.full_name.lowercased() == repo.fullName else { throw GitHubInspectorIssue.notPublic }
        guard item.id > 0, item.stargazers_count >= 0, item.open_issues_count >= 0,
              validDate(item.updated_at, now: clock()), item.pushed_at.map({ validDate($0, now: clock()) }) ?? true
        else { throw GitHubInspectorIssue.malformed }
        var rows: [GitHubPublicRow] = [], partial = false
        for route in [GitHubPublicRoute.issues, .pulls] where route != .issues || item.has_issues {
            let reply = try await read(route, repo: repo)
            let decoded = try decode([Row].self, reply.body)
            guard decoded.count <= GitHubPublicRoute.pageSize, Set(decoded.map(\.number)).count == decoded.count,
                  decoded.allSatisfy({ $0.number > 0 && validDate($0.updated_at, now: clock()) }) else { throw GitHubInspectorIssue.malformed }
            // Issues endpoint also returns PRs; skip them rather than
            // duplicate or mislabel. Pulls endpoint provides its own page.
            partial = partial || reply.nextPage || decoded.count == GitHubPublicRoute.pageSize
            rows += decoded.filter { route != .issues || $0.pull_request == nil }.map {
                .init(kind: route == .issues ? .issue : .pullRequest, number: $0.number,
                      title: cleanTitle($0.title), state: $0.state, updatedAt: $0.updated_at,
                      draft: route == .pulls ? $0.draft : nil)
            }
        }
        rows.sort { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
        try Task.checkCancellation()
        return .init(repository: repo, archived: item.archived, hasIssues: item.has_issues,
                     stars: item.stargazers_count, openIssueAndPRCount: item.open_issues_count,
                     updatedAt: item.updated_at, pushedAt: item.pushed_at, rows: rows,
                     partial: partial, fetched: clock(), repositoryID: item.id)
    }
}
