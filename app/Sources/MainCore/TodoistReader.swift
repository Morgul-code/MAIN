import Foundation
import MainDomain

package enum TodoistIssue: Error, Equatable, LocalizedError, Sendable {
    case token, unauthorized, quota, unavailable, invalid, limit
    package var errorDescription: String? {
        switch self {
        case .token: "Введите действительный API-токен Todoist."
        case .unauthorized: "Todoist отклонил токен или доступ."
        case .quota: "Лимит Todoist исчерпан. Повторите вручную позже."
        case .unavailable: "Не удалось получить список Todoist."
        case .invalid: "Ответ Todoist не соответствует формату; данные не были заменены."
        case .limit: "Слишком много страниц Todoist. Неполный список не сохранён."
        }
    }
}

package struct TodoistTask: Identifiable, Equatable, Sendable {
    package let id, title: String
    package let due: String?, deadline: String?
    package let recurring, overdue: Bool
    package let priority: Int
    package let dueAt, deadlineAt: Date?
    package var safeToCopy: Bool {
        !recurring && (1...180).contains(title.count) && title.utf8.count <= 1440 &&
        !title.contains(where: \.isNewline) && !title.unicodeScalars.contains { $0.value < 32 } &&
        (due == nil || dueAt != nil) && (deadline == nil || deadlineAt != nil)
    }

    var source: String { "Todoist · " + id }
    func draft(now: Date) throws -> Draft {
        guard safeToCopy else { throw DomainError.invalid }
        var d = Draft(title, kind: .task)
        d.source = source
        d.sensitivity = .device
        d.localContext = true
        d.audience = nil
        d.due = deadlineAt ?? dueAt
        d.priority = priority >= 3 ? .high : (priority == 1 ? .low : .normal)
        d.observed = now
        try d.validate()
        return d
    }
}

package struct TodoistSnapshot: Sendable {
    package let tasks: [TodoistTask]
    package let fetched: Date
}

/// Enforces read-only endpoint and the two explicit narrow filters. No write,
/// OAuth refresh, model prompt, automatic retry or background fetch is available.
@MainActor package final class TodoistReader {
    private let http: any Transport
    package convenience init() { self.init(http: HTTP()) }
    init(http: any Transport) { self.http = http }

    package static func validToken(_ token: String) -> Bool {
        (20...256).contains(token.utf8.count) &&
            token.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 95, 46].contains($0) }
    }

    private struct Page: Decodable {
        let results: [Row]
        let next_cursor: String?
    }
    private struct Row: Decodable {
        struct DateField: Decodable {
            let date: String
            let is_recurring: Bool?
        }
        let id, content: String
        let priority: Int
        let due, deadline: DateField?
    }

    package func todayAndOverdue(token: String, now: Date = Date(), zone: TimeZone = Intent.zone) async throws -> TodoistSnapshot {
        guard Self.validToken(token) else { throw TodoistIssue.token }
        var tasks: [TodoistTask] = [], known = Set<String>()
        for filter in ["overdue", "today"] {
            var cursor: String?, visited = Set<String>()
            for pageNumber in 0..<5 {
                try Task.checkCancellation()
                var parts = URLComponents(string: "https://api.todoist.com/api/v1/tasks/filter")!
                parts.queryItems = [.init(name: "query", value: filter), .init(name: "lang", value: "en"), .init(name: "limit", value: "100")]
                if let cursor { parts.queryItems?.append(.init(name: "cursor", value: cursor)) }
                var request = URLRequest(url: parts.url!)
                request.httpMethod = "GET"
                request.timeoutInterval = 20
                request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                let reply: Reply
                do { reply = try await http.fetch(request) }
                catch is CancellationError { throw CancellationError() }
                catch { throw TodoistIssue.unavailable }
                switch reply.status {
                case 200: break
                case 401, 403: throw TodoistIssue.unauthorized
                case 429: throw TodoistIssue.quota
                default: throw TodoistIssue.unavailable
                }
                guard let page = try? JSONDecoder().decode(Page.self, from: reply.body), page.results.count <= 100 else {
                    throw TodoistIssue.invalid
                }
                for row in page.results {
                    guard (1...100).contains(row.id.count),
                          row.id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 95].contains($0) }),
                          (1...2000).contains(row.content.count), (1...4).contains(row.priority),
                          (row.due?.date.count ?? 0) <= 64, (row.deadline?.date.count ?? 0) <= 64
                    else { throw TodoistIssue.invalid }
                    guard known.insert(row.id).inserted else { continue }
                    tasks.append(.init(id: row.id, title: row.content, due: row.due?.date,
                                       deadline: row.deadline?.date, recurring: row.due?.is_recurring == true,
                                       overdue: filter == "overdue", priority: row.priority,
                                       dueAt: row.due.flatMap { Self.date($0.date, zone: zone) },
                                       deadlineAt: row.deadline.flatMap { Self.date($0.date, zone: zone) }))
                }
                guard let next = page.next_cursor, !next.isEmpty else { break }
                guard next.utf8.count <= 4096, visited.insert(next).inserted, pageNumber < 4 else { throw TodoistIssue.limit }
                cursor = next
            }
        }
        tasks.sort {
            if $0.overdue != $1.overdue { return $0.overdue }
            if $0.priority != $1.priority { return $0.priority > $1.priority }
            let a = $0.deadlineAt ?? $0.dueAt ?? .distantFuture, b = $1.deadlineAt ?? $1.dueAt ?? .distantFuture
            return a == b ? $0.id < $1.id : a < b
        }
        return .init(tasks: tasks, fetched: now)
    }

    nonisolated static func date(_ raw: String, zone: TimeZone) -> Date? {
        // Full-day dates map to the end of the given local day, not midnight.
        if raw.count == 10 {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = zone
            f.dateFormat = "yyyy-MM-dd"
            guard let start = f.date(from: raw), f.string(from: start) == raw else { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            return calendar.date(byAdding: .day, value: 1, to: start)?.addingTimeInterval(-1)
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let utc = iso.date(from: raw) { return utc }
        iso.formatOptions = [.withInternetDateTime]
        if let utc = iso.date(from: raw) { return utc }
        // Floating Todoist date/times explicitly use the owner's timezone.
        guard let match = raw.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?$"#, options: .regularExpression),
              match == raw.startIndex..<raw.endIndex else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let base = String(raw.prefix(19))
        guard let date = f.date(from: base), f.string(from: date) == base else { return nil }
        return date
    }
}
