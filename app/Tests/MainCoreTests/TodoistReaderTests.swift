import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import MainDomain
import Testing
@testable import MainCore

@MainActor private final class TodoistHTTP: Transport {
    var replies: [Reply] = [], requests: [URLRequest] = []
    func page(_ items: [[String: Any]], cursor: String? = nil, status: Int = 200) throws {
        replies.append(.init(status: status, body: try JSONSerialization.data(withJSONObject: [
            "results": items, "next_cursor": cursor as Any? ?? NSNull()
        ])))
    }
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        guard !replies.isEmpty else { throw Failure.denied }
        return replies.removeFirst()
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        throw Failure.denied
    }
}

@MainActor struct TodoistReaderTests {
    private let token = String(repeating: "t", count: 40)
    private func row(_ id: String, _ content: String, priority: Int = 1, date: String? = nil, recurring: Bool = false) -> [String: Any] {
        var item: [String: Any] = ["id": id, "content": content, "priority": priority]
        if let date { item["due"] = ["date": date, "is_recurring": recurring] }
        return item
    }

    @Test func readsTwoNarrowFiltersAndPaginatesNoWrites() async throws {
        let http = TodoistHTTP()
        try http.page([row("overdue-one", "Синтетическое просроченное", date: "2026-12-24")], cursor: "opaque+a")
        try http.page([row("overdue-two", "Синтетическое важное", priority: 4, date: "2026-12-24")])
        try http.page([row("overdue-one", "Дубликат"), row("today-one", "Синтетическое сегодня", date: "2026-12-26")])
        let result = try await TodoistReader(http: http).todayAndOverdue(token: token)
        #expect(result.tasks.map(\.id) == ["overdue-two", "overdue-one", "today-one"])
        #expect(result.tasks.map(\.overdue) == [true, true, false])
        #expect(http.requests.count == 3)
        #expect(http.requests.allSatisfy {
            $0.httpMethod == "GET" && $0.httpBody == nil && $0.url?.host == "api.todoist.com" &&
            $0.url?.path == "/api/v1/tasks/filter" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer " + token
        })
        let items = http.requests.compactMap { URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)?.queryItems }
        #expect(items.map { $0.first(where: { $0.name == "query" })?.value } == ["overdue", "overdue", "today"])
        #expect(items[1].first(where: { $0.name == "cursor" })?.value == "opaque+a")
    }

    @Test func quotaAndInvalidTokenDoNotRetry() async throws {
        let http = TodoistHTTP(), reader = TodoistReader(http: http)
        await #expect(throws: TodoistIssue.token) { _ = try await reader.todayAndOverdue(token: "bad\r\n") }
        #expect(http.requests.isEmpty)
        try http.page([], status: 429)
        await #expect(throws: TodoistIssue.quota) { _ = try await reader.todayAndOverdue(token: token) }
        #expect(http.requests.count == 1)
    }

    @Test func repeatedCursorAndBadPayloadFailClosed() async throws {
        let http = TodoistHTTP(), reader = TodoistReader(http: http)
        try http.page([], cursor: "same")
        try http.page([], cursor: "same")
        await #expect(throws: TodoistIssue.limit) { _ = try await reader.todayAndOverdue(token: token) }
        #expect(http.requests.count == 2)
        try http.page([row("unsafe/id", "Синтетическая запись")])
        await #expect(throws: TodoistIssue.invalid) { _ = try await reader.todayAndOverdue(token: token) }
    }

    @Test func fullDayAndFloatingTimeAndUTCStayDistinct() throws {
        let zone = TimeZone(identifier: "Europe/Moscow")!
        let full = try #require(TodoistReader.date("2026-12-26", zone: zone))
        let floating = try #require(TodoistReader.date("2026-12-26T14:30:00.000000", zone: zone))
        let utc = try #require(TodoistReader.date("2026-12-26T11:30:00Z", zone: zone))
        #expect(floating == utc && Schedule.minute(full) == 23*60 + 59)
        #expect(TodoistReader.date("2026-02-31", zone: zone) == nil)
    }

    @Test func recurringAndMalformedDatesCannotBeCopied() async throws {
        let http = TodoistHTTP()
        try http.page([row("one", "Синтетическое занятие", date: "2026-12-25", recurring: true)])
        try http.page([row("two", "Некорректная дата", date: "bad"), row("three", "Обычная задача", date: "2026-12-26")])
        let result = try await TodoistReader(http: http).todayAndOverdue(token: token)
        #expect(result.tasks.filter(\.safeToCopy).map(\.id) == ["three"])
        let d = try #require(result.tasks.first(where: { $0.safeToCopy })).draft(now: Date())
        #expect(d.isTask && d.sensitivity == .device && d.audience == nil && d.booking == nil)
    }
}
