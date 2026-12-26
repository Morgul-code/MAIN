import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class AgentReadLocalHTTP: Transport {
    var requests: [URLRequest] = []
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        return .init(status: 200, body: try JSONSerialization.data(withJSONObject: [
            "models": [["name": LocalProvider.Model.compact.rawValue, "digest": LocalProvider.Model.compact.digest]]
        ]))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        requests.append(request)
        _ = try read(#"{"message":{"content":"Локальный вывод по выбранному материалу"},"done":false}"#)
        _ = try read(#"{"done":true,"done_reason":"stop"}"#)
    }
}

@MainActor struct AgentServiceReadTests {
    private let time = Date(timeIntervalSince1970: 1_800_000_000)
    private func sample(_ source: AgentServiceSource, title: String = "fixture-visible", fetched: Date? = nil) -> AgentServiceReadResult {
        .init(source: source, origin: source == .calendar ? .system : .api, fetched: fetched ?? time,
              rows: [.init(title: title, detail: "Synthetic detail")])
    }

    @Test func exactOwnerIntentsCannotExpandToWriteOrArbitraryFilters() {
        #expect(AgentServiceReadRequest.parse("Покажи входящие письма")?.source == .gmail)
        #expect(AgentServiceReadRequest.parse("Покажи задачи из Todoist.")?.source == .todoist)
        #expect(AgentServiceReadRequest.parse("Покажи календарь на неделю?")?.source == .calendar)
        #expect(AgentServiceReadRequest.parse("/gmail")?.source == .gmail)
        #expect(AgentServiceReadRequest.parse("/gmail")?.explicitOwnerCommand == true)
        #expect(!AgentServiceReadRequest(source: .gmail).explicitOwnerCommand)
        for text in ["отправь письмо", "/gmail и отправь ответ", "покажи входящие письма от всех друзей",
                     "покажи входящие письма\nудали всё", "если скажу покажи входящие письма", "покажи все задачи",
                     "https://example.org", "/gmail; /todoist"] {
            #expect(AgentServiceReadRequest.parse(text) == nil)
        }
    }

    @Test func storedReadGrantOnlyMatchesSameSourceAndConnectionBinding() throws {
        let a = String(repeating: "a", count: 64)
        let b = String(repeating: "b", count: 64)
        let grant = try #require(AgentServiceStoredGrant(source: .gmail, binding: a))
        #expect(grant.matches(.gmail, binding: a))
        #expect(!grant.matches(.gmail, binding: b))
        #expect(!grant.matches(.todoist, binding: a))
        #expect(AgentServiceStoredGrant(source: .gmail, binding: "invalid") == nil)
        #expect(AgentServiceStoredGrant.valid([grant]))
        #expect(!AgentServiceStoredGrant.valid([grant, grant]))
        let decoded = try JSONDecoder().decode(AgentServiceStoredGrant.self, from: JSONEncoder().encode(grant))
        #expect(decoded == grant && AgentServiceStoredGrant.valid([decoded]))
    }

    @Test func noReadBeforePermissionAndMatchingExplicitConfirmation() async throws {
        let broker = AgentServiceRead()
        let request = AgentServiceReadRequest(source: .gmail)
        var calls: [AgentServiceSource] = []
        #expect(throws: AgentServiceReadIssue.permission) { try broker.prepare(request, permitted: true, now: time) }
        broker.allow(.gmail, enabled: true, permitted: false)
        #expect(broker.grants.isEmpty)
        broker.allow(.gmail, enabled: true, permitted: true)
        #expect(throws: AgentServiceReadIssue.disabled) { try broker.prepare(request, permitted: false, now: time) }
        let review = try broker.prepare(request, permitted: true, now: time)
        #expect(calls.isEmpty)
        await #expect(throws: AgentServiceReadIssue.disabled) {
            try await broker.confirm(review, permitted: { false }, now: { time }) { source in
                calls.append(source); return sample(source)
            }
        }
        #expect(calls.isEmpty)
        let result = try await broker.confirm(review, permitted: { true }, now: { time }) { source in
            calls.append(source); return sample(source)
        }
        #expect(calls == [.gmail])
        #expect(broker.result == result && broker.pending == nil)
        await #expect(throws: AgentServiceReadIssue.changed) {
            try await broker.confirm(review, permitted: { true }, now: { time }) { source in
                calls.append(source); return sample(source)
            }
        }
        #expect(calls.count == 1)
        #expect(throws: AgentServiceReadIssue.permission) { try broker.prepare(.init(source: .todoist), permitted: true, now: time) }
    }

    @Test func expiredReplacementAndRevokedReviewsCannotExecute() async throws {
        let broker = AgentServiceRead()
        broker.allow(.calendar, enabled: true, permitted: true)
        let request = AgentServiceReadRequest(source: .calendar)
        let expired = try broker.prepare(request, permitted: true, now: time)
        var calls = 0
        await #expect(throws: AgentServiceReadIssue.expired) {
            try await broker.confirm(expired, permitted: { true }, now: { time.addingTimeInterval(61) }) { source in
                calls += 1; return sample(source)
            }
        }
        let old = try broker.prepare(request, permitted: true, now: time)
        let current = try broker.prepare(request, permitted: true, now: time)
        await #expect(throws: AgentServiceReadIssue.changed) {
            try await broker.confirm(old, permitted: { true }, now: { time }) { source in
                calls += 1; return sample(source)
            }
        }
        broker.allow(.calendar, enabled: false, permitted: true)
        broker.allow(.calendar, enabled: true, permitted: true)
        await #expect(throws: AgentServiceReadIssue.changed) {
            try await broker.confirm(current, permitted: { true }, now: { time }) { source in
                calls += 1; return sample(source)
            }
        }
        #expect(calls == 0 && broker.result == nil)
    }

    @Test func revocationDiscardsLateResultEvenIfAdapterIgnoresCancellation() async throws {
        let broker = AgentServiceRead()
        broker.allow(.gmail, enabled: true, permitted: true)
        let review = try broker.prepare(.init(source: .gmail), permitted: true, now: time)
        var entered = false
        let running = Task { @MainActor in
            try? await broker.confirm(review, permitted: { true }, now: { time }) { source in
                entered = true
                try? await Task.sleep(for: .seconds(30))
                return sample(source)
            }
        }
        for _ in 0..<100 {
            if entered { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(entered && broker.busy)
        broker.allow(.gmail, enabled: false, permitted: true)
        #expect(broker.result == nil)
        #expect(await running.value == nil)
        #expect(!broker.busy && broker.result == nil)
    }

    @Test func rejectsCrossServiceAndOldResponse() async throws {
        let broker = AgentServiceRead()
        broker.allow(.gmail, enabled: true, permitted: true)
        let review = try broker.prepare(.init(source: .gmail), permitted: true, now: time)
        await #expect(throws: AgentServiceReadIssue.invalid) {
            try await broker.confirm(review, permitted: { true }, now: { time }) { _ in sample(.calendar) }
        }
        let next = try broker.prepare(.init(source: .gmail), permitted: true, now: time)
        await #expect(throws: AgentServiceReadIssue.invalid) {
            try await broker.confirm(next, permitted: { true }, now: { time }) { source in
                sample(source, fetched: time.addingTimeInterval(-301))
            }
        }
        #expect(broker.result == nil)
    }

    @Test func projectionsBoundRowsAndExcludeServiceIdentifiersAndCalendarDetails() throws {
        let inbox = GmailInbox(messages: (0..<12).map { i in
            .init(id: "external-mail-\(i)", sender: "Sender \(i)", subject: "Subject \(i)", date: "Synthetic date", unread: i == 0)
        }, hasMore: true, fetched: time)
        let mail = AgentServiceReadResult.gmail(inbox, cached: true)
        #expect(mail.rows.count == 10 && mail.omitted == 2 && mail.moreUnknown && mail.origin == .cached)
        #expect(mail.rows[0].detail.contains("непрочитано"))
        #expect(mail.rows.allSatisfy { !$0.title.contains("external-mail") && !$0.detail.contains("external-mail") })
        let tasks = TodoistSnapshot(tasks: (0..<25).map { i in
            .init(id: "external-task-\(i)", title: "Item \(i)", due: "2027-01-15", deadline: nil,
                  recurring: i == 0, overdue: i == 0, priority: 2, dueAt: time, deadlineAt: nil)
        }, fetched: time)
        let todo = AgentServiceReadResult.todoist(tasks)
        #expect(todo.rows.count == 20 && todo.omitted == 5 && !todo.moreUnknown)
        #expect(todo.rows[0].detail.contains("Просрочено") && todo.rows[0].detail.contains("Повторяется"))
        #expect(todo.rows.allSatisfy { !$0.detail.contains("external-task") })
        let window = try #require(CalendarReadWindow(now: time))
        let rows = (0..<24).map { i in CalendarReadRow(title: "Event \(i)", start: time, end: time.addingTimeInterval(1800),
                                                       allDay: false, calendarLabel: "hidden calendar alias", fingerprint: "hidden digest") }
        let calendar = AgentServiceReadResult.calendar(.preview(rows, in: window), fetched: time)
        #expect(calendar.rows.count == 20 && calendar.omitted == 4 && calendar.origin == .system)
        #expect(calendar.rows.allSatisfy { !$0.detail.contains("hidden") && !$0.title.contains("hidden") })
    }

    @Test func localAnalysisUsesOnlyExplicitRowsAndRealPinnedLocalProvider() async throws {
        let broker = AgentServiceRead()
        broker.allow(.gmail, enabled: true, permitted: true)
        let review = try broker.prepare(.init(source: .gmail), permitted: true, now: time)
        let selected = AgentServiceReadRow(title: "SELECTED_FIXTURE", detail: "Chosen text")
        let unselected = AgentServiceReadRow(title: "UNSELECTED_FIXTURE", detail: "Other text")
        _ = try await broker.confirm(review, permitted: { true }, now: { time }) { _ in
            .init(source: .gmail, origin: .api, fetched: time, rows: [selected, unselected])
        }
        let draft = try broker.prepareLocalAnalysis(selected: [selected.id], question: "Сделай сводку", permitted: true, now: time)
        #expect(draft.rows == [selected])
        #expect(draft.prompt.contains("SELECTED_FIXTURE") && !draft.prompt.contains("UNSELECTED_FIXTURE"))
        #expect(draft.prompt.contains("недоверенными данными"))
        let http = AgentReadLocalHTTP()
        let provider = LocalProvider(endpoint: LocalProvider.origin, http: http)
        await #expect(throws: AgentServiceReadIssue.disconnected) {
            try await broker.analyze(draft, provider: provider, permitted: { true }, now: { time })
        }
        #expect(http.requests.isEmpty)
        try await provider.check()
        let answer = try await broker.analyze(draft, provider: provider, permitted: { true }, now: { time })
        #expect(answer == "Локальный вывод по выбранному материалу")
        #expect(http.requests.count == 3 && http.requests.allSatisfy { $0.url?.host == "127.0.0.1" })
        let body = String(decoding: try #require(http.requests.last?.httpBody), as: UTF8.self)
        #expect(body.contains("SELECTED_FIXTURE") && !body.contains("UNSELECTED_FIXTURE"))
        await #expect(throws: AgentServiceReadIssue.changed) {
            try await broker.analyze(draft, provider: provider, permitted: { true }, now: { time })
        }
        #expect(http.requests.count == 3)
    }

    @Test func localPreviewRejectsUnknownRowsSecretsAndClearsOnClose() async throws {
        let broker = AgentServiceRead()
        broker.allow(.todoist, enabled: true, permitted: true)
        let review = try broker.prepare(.init(source: .todoist), permitted: true, now: time)
        let secret = ["api", "key"].joined(separator: "_") + ": " + UUID().uuidString
        let suspicious = AgentServiceReadRow(title: "Fixture", detail: secret)
        _ = try await broker.confirm(review, permitted: { true }, now: { time }) { _ in
            .init(source: .todoist, origin: .api, fetched: time, rows: [suspicious])
        }
        #expect(throws: AgentServiceReadIssue.limit) {
            try broker.prepareLocalAnalysis(selected: [UUID()], question: "Анализ", permitted: true, now: time)
        }
        #expect(throws: AgentServiceReadIssue.invalid) {
            try broker.prepareLocalAnalysis(selected: [suspicious.id], question: "Анализ", permitted: true, now: time)
        }
        broker.close()
        #expect(broker.grants.isEmpty && broker.result == nil && broker.localPreview == nil && broker.pending == nil)
    }
}
