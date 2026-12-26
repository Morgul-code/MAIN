import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class AgentWriteHTTP: Transport {
    enum Response { case reply(Reply), failure }
    var replies: [Response] = []
    var sent: [URLRequest] = []
    func enqueue(_ object: Any, status: Int = 200) throws {
        replies.append(.reply(.init(status: status, body: try JSONSerialization.data(withJSONObject: object))))
    }
    func empty(_ status: Int) { replies.append(.reply(.init(status: status, body: Data()))) }
    func fail() { replies.append(.failure) }
    func fetch(_ request: URLRequest) async throws -> Reply {
        sent.append(request)
        guard !replies.isEmpty else { throw Failure.offline }
        switch replies.removeFirst() {
        case .reply(let value): return value
        case .failure: throw URLError(.notConnectedToInternet)
        }
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        throw Failure.denied
    }
}

@MainActor private final class CreationVaultFixture: TodoistCreationVault {
    let token = UUID().uuidString
    var pending: TodoistCreationTicket?
    var optedIn = true
    var failRelease = false
    func beginTaskCreation() throws -> TodoistCreationTicket {
        guard optedIn else { throw TodoistWriteIssue.optIn }
        guard pending == nil else { throw TodoistWriteIssue.pending }
        let ticket = TodoistCreationTicket(token: token, id: UUID())
        pending = ticket; return ticket
    }
    func finishTaskCreation(_ ticket: TodoistCreationTicket) throws {
        guard !failRelease, ticket == pending else { throw Failure.storage }
        pending = nil
    }
}

@MainActor private final class WriteLockFixture: AgentServiceWriteLock {
    var markers: [AgentServiceWriteKind: UUID] = [:]
    var onBegin: (() -> Void)?
    var failRelease = false
    func begin(_ kind: AgentServiceWriteKind) throws -> UUID {
        guard markers[kind] == nil else { throw AgentServiceWriteIssue.pending }
        let id = UUID(); markers[kind] = id; onBegin?(); return id
    }
    func finish(_ kind: AgentServiceWriteKind, id: UUID) throws {
        guard markers[kind] == id, !failRelease else { throw AgentServiceWriteIssue.storage }
        markers[kind] = nil
    }
}

@MainActor private final class CalendarWriterFixture: AgentCalendarCommitter {
    var current: AgentCalendarWriteTarget?
    var alreadyExists = false
    var outcome: AgentCalendarCommitResult = .verified
    var committed: [CalendarCreateDraft] = []
    init(_ target: AgentCalendarWriteTarget) { current = target }
    func resolve(_ expected: AgentCalendarWriteTarget) -> AgentCalendarWriteTarget? { current }
    func duplicate(_ draft: CalendarCreateDraft) throws -> Bool { alreadyExists }
    func commit(_ draft: CalendarCreateDraft, expected: AgentCalendarWriteTarget) -> AgentCalendarCommitResult {
        committed.append(draft); return outcome
    }
}

@MainActor struct AgentServiceWriteTests {
    private let time = Date(timeIntervalSince1970: 1_800_000_000)
    private let binding = String(repeating: "a", count: 64)
    private let otherBinding = String(repeating: "b", count: 64)
    private let fixtureTitle = "Подготовить чертёж"

    private func createPreview() throws -> AgentServiceWritePreview {
        try AgentServiceWrite().prepare(.todoistCreate(title: fixtureTitle), binding: binding, permitted: true, now: time)
    }
    private func candidate() -> TodoistTask {
        .init(id: "fixture-task", title: fixtureTitle, due: nil, deadline: nil, recurring: false, overdue: false,
              priority: 1, dueAt: nil, deadlineAt: nil)
    }
    private func currentTask(revision: String = "2025-01-21T21:28:43Z",
                             title: String? = nil, recurring: Bool = false) -> [String: Any] {
        ["id": candidate().id, "content": title ?? fixtureTitle, "user_id": "123", "project_id": "fixture-project",
         "updated_at": revision, "checked": false, "is_deleted": false, "parent_id": NSNull(),
         "completed_at": NSNull(), "due": recurring ? ["date":"2027-01-13", "is_recurring":true] as [String: Any] : NSNull()]
    }
    private func children(_ http: AgentWriteHTTP, active: Bool = false) throws {
        try http.enqueue(["results": active ? [["id":"fixture-child"]] : [], "next_cursor":NSNull()])
    }
    private func completionPreview(_ http: AgentWriteHTTP, token: String) async throws -> AgentServiceWritePreview {
        try http.enqueue(currentTask()); try children(http)
        let target = try await AgentTodoistCloser(http: http).inspect(candidate(), token: token)
        return try AgentServiceWrite().prepare(.todoistComplete(target), binding: binding, permitted: true, now: time)
    }
    private func calendarTarget() -> AgentCalendarWriteTarget {
        .init(calendarID: "calendar-fixture", sourceID: "source-fixture", title: "Synthetic calendar", sourceTitle: "Fixture source")
    }
    private func calendarPreview(_ target: AgentCalendarWriteTarget) throws -> AgentServiceWritePreview {
        try AgentServiceWrite().prepare(.calendarCreate(target: target, title: "Fixture event",
            start: time.addingTimeInterval(3600), end: time.addingTimeInterval(7200)), binding: binding, permitted: true, now: time)
    }

    @Test func ingressReservesBrokenCompletionWithoutAuthorizing() {
        #expect(AgentServiceWriteIngress.matchesCompletion("Заверши задачу в Todoist: чертёж"))
        #expect(AgentServiceWriteIngress.matchesCompletion("Закрой все задачи в Todoist"))
        #expect(AgentServiceWriteIngress.matchesCompletion("Отметь выполненной задачу в тодоист"))
        #expect(AgentServiceWriteIngress.matchesCompletion("Complete task in Todoist"))
        #expect(!AgentServiceWriteIngress.matchesCompletion("Добавь задачу в Todoist: план"))
        #expect(AgentServiceWriteRequest.parse("Закрой все задачи в Todoist") == nil)
        #expect(AgentServiceWriteRequest.parse("Отметь выполненной задачу в тодоист") == nil)
    }

    @Test func ownerParsingIsExactAndNeverCreatesPermissionOrTargets() {
        #expect(AgentServiceWriteRequest.parse("Добавь задачу в Todoist: подготовить чертёж")?.kind == .todoistCreate)
        #expect(AgentServiceWriteRequest.parse("Заверши задачу в Todoist: подготовить чертёж")?.kind == .todoistComplete)
        #expect(AgentServiceWriteRequest.parse("Добавь в календарь: тренировка, завтра в 18:30, 60 минут", now: time)?.kind == .calendarCreate)
        #expect(AgentServiceWriteRequest.parse("Удали задачу в Todoist: чертёж") == nil)
        #expect(AgentServiceWriteRequest.parse("Заверши задачу в Todoist: чертёж; удали остальные") == nil)
        #expect(AgentServiceWriteRequest.parse("если скажу заверши задачу в Todoist: чертёж") == nil)
        let suggestion = AgentServiceWriteRequest(kind: .todoistComplete, title: "Чертёж")
        #expect(!suggestion.explicitOwnerCommand && suggestion.start == nil && suggestion.end == nil)
    }

    @Test func exactReviewConsumedOnceMismatchExpiryAndReplacementRejected() async throws {
        let broker = AgentServiceWrite()
        let payload = AgentServiceWritePayload.todoistCreate(title: fixtureTitle)
        var calls = 0
        #expect(throws: AgentServiceWriteIssue.disabled) { try broker.prepare(payload, binding: binding, permitted: false, now: time) }
        let mismatched = try broker.prepare(payload, binding: binding, permitted: true, now: time)
        await #expect(throws: AgentServiceWriteIssue.changed) {
            try await broker.confirm(mismatched, permitted: { true }, binding: { otherBinding }, now: { time }) { review in
                calls += 1; return .init(preview: review.preview, status: .confirmed, message: "mock")
            }
        }
        let expired = try broker.prepare(payload, binding: binding, permitted: true, now: time)
        await #expect(throws: AgentServiceWriteIssue.expired) {
            try await broker.confirm(expired, permitted: { true }, binding: { binding }, now: { time.addingTimeInterval(61) }) { review in
                calls += 1; return .init(preview: review.preview, status: .confirmed, message: "mock")
            }
        }
        let old = try broker.prepare(payload, binding: binding, permitted: true, now: time)
        let current = try broker.prepare(payload, binding: binding, permitted: true, now: time)
        await #expect(throws: AgentServiceWriteIssue.changed) {
            try await broker.confirm(old, permitted: { true }, binding: { binding }, now: { time }) { review in
                calls += 1; return .init(preview: review.preview, status: .confirmed, message: "mock")
            }
        }
        let receipt = try await broker.confirm(current, permitted: { true }, binding: { binding }, now: { time }) { review in
            calls += 1; return .init(preview: review.preview, status: .confirmed, message: "mock")
        }
        #expect(receipt.status == .confirmed && broker.receipt == receipt && calls == 1)
        await #expect(throws: AgentServiceWriteIssue.changed) {
            try await broker.confirm(current, permitted: { true }, binding: { binding }, now: { time }) { review in
                calls += 1; return .init(preview: review.preview, status: .confirmed, message: "mock")
            }
        }
        #expect(calls == 1)
    }

    @Test func dispatchTicketCanBeClaimedOnlyOnceAfterOwnerConfirmation() async throws {
        let broker = AgentServiceWrite()
        let review = try broker.prepare(.todoistCreate(title: fixtureTitle), binding: binding, permitted: true, now: time)
        let receipt = try await broker.confirm(review, permitted: { true }, binding: { binding }, now: { time }) { ticket in
            #expect(ticket.preview == review)
            #expect(ticket.claim())
            #expect(!ticket.claim())
            return .init(preview: ticket.preview, status: .confirmed, message: "mock")
        }
        #expect(receipt.status == .confirmed)
    }

    @Test func cancellationAfterDispatchDoesNotDiscardConfirmedReceiptOrAllowSecondWrite() async throws {
        let broker = AgentServiceWrite()
        let payload = AgentServiceWritePayload.todoistCreate(title: fixtureTitle)
        let review = try broker.prepare(payload, binding: binding, permitted: true, now: time)
        var entered = false
        let running = Task { @MainActor in
            try await broker.confirm(review, permitted: { true }, binding: { binding }, now: { time }) { checked in
                entered = true
                try? await Task.sleep(for: .seconds(30))
                // Mock service already accepted the write.
                return .init(preview: checked.preview, status: .confirmed, message: "confirmed mock")
            }
        }
        for _ in 0..<100 {
            if entered { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(entered && broker.busy)
        broker.cancel()
        #expect(throws: AgentServiceWriteIssue.busy) { try broker.prepare(payload, binding: binding, permitted: true, now: time) }
        let result = try await running.value
        #expect(result.status == .confirmed && broker.receipt == result && !broker.busy)
    }

    @Test func todoistCreationRequiresExistingOptInAndActualCredentialBinding() async throws {
        let preview = try createPreview()
        let vault = CreationVaultFixture(), http = AgentWriteHTTP()
        vault.optedIn = false
        let denied = await AgentTodoistCreateGateway.perform(preview, vault: vault, writer: TodoistTaskWriter(http: http)) { _ in true }
        #expect(denied.status == .notSent && http.sent.isEmpty && vault.pending == nil)
        vault.optedIn = true
        let changed = await AgentTodoistCreateGateway.perform(preview, vault: vault, writer: TodoistTaskWriter(http: http)) { _ in false }
        #expect(changed.status == .notSent && http.sent.isEmpty && vault.pending == nil)
        try http.enqueue(["id":"fixture-created", "content": fixtureTitle])
        let confirmed = await AgentTodoistCreateGateway.perform(preview, vault: vault, writer: TodoistTaskWriter(http: http)) { $0 == vault.token }
        #expect(confirmed.status == .confirmed && confirmed.reference == "fixture-created" && vault.pending == nil)
        let sent = try #require(http.sent.first)
        #expect(sent.url?.absoluteString == "https://api.todoist.com/api/v1/tasks" && sent.httpMethod == "POST")
        let body = try #require(sent.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: String])
        #expect(json == ["content":fixtureTitle])
    }

    @Test func uncertainTodoistCreateRetainsLockAndDoesNotRetry() async throws {
        let preview = try createPreview()
        let vault = CreationVaultFixture(), http = AgentWriteHTTP()
        http.fail()
        let uncertain = await AgentTodoistCreateGateway.perform(preview, vault: vault, writer: TodoistTaskWriter(http: http)) { _ in true }
        #expect(uncertain.status == .uncertain && uncertain.lockRetained && vault.pending != nil)
        let blocked = await AgentTodoistCreateGateway.perform(preview, vault: vault, writer: TodoistTaskWriter(http: http)) { _ in true }
        #expect(blocked.status == .notSent && blocked.lockRetained && http.sent.count == 1)

        let other = CreationVaultFixture()
        try http.enqueue(["error":"rejected"], status: 400)
        let rejected = await AgentTodoistCreateGateway.perform(preview, vault: other, writer: TodoistTaskWriter(http: http)) { _ in true }
        #expect(rejected.status == .rejected && other.pending == nil)
    }

    @Test func completesOnlyExactActiveLeafAfterRevisionRecheck() async throws {
        let http = AgentWriteHTTP(), lock = WriteLockFixture(), token = UUID().uuidString
        let preview = try await completionPreview(http, token: token)
        try http.enqueue(currentTask()); try children(http); http.empty(204)
        let value = await AgentTodoistCloseGateway.perform(preview, token: token, lock: lock,
                                                           writer: AgentTodoistCloser(http: http)) { true }
        #expect(value.status == .confirmed && value.reference == candidate().id && lock.markers.isEmpty)
        #expect(http.sent.count == 5)
        #expect(http.sent.dropLast().allSatisfy { $0.httpMethod == "GET" })
        let write = try #require(http.sent.last)
        #expect(write.url?.absoluteString == "https://api.todoist.com/api/v1/tasks/fixture-task/close")
        #expect(write.httpMethod == "POST" && write.httpBody == nil)
        #expect(http.sent[1].url?.absoluteString.contains("parent_id=fixture-task") == true)
        #expect(http.sent[3].url?.absoluteString.contains("parent_id=fixture-task") == true)
    }

    @Test func blocksRecurrenceChildrenChangedRevisionAndMalformedResponse() async throws {
        let token = UUID().uuidString
        for change in 0..<4 {
            let http = AgentWriteHTTP(), lock = WriteLockFixture()
            let preview = try await completionPreview(http, token: token)
            if change == 0 { try http.enqueue(currentTask(revision: "2025-01-22T21:28:43Z")); try children(http) }
            else if change == 1 { try http.enqueue(currentTask(recurring: true)) }
            else if change == 2 { try http.enqueue(currentTask()); try children(http, active: true) }
            else {
                var response = currentTask(); response.removeValue(forKey: "due")
                try http.enqueue(response)
            }
            let value = await AgentTodoistCloseGateway.perform(preview, token: token, lock: lock,
                                                               writer: AgentTodoistCloser(http: http)) { true }
            #expect(value.status == .notSent && lock.markers.isEmpty)
            #expect(http.sent.allSatisfy { $0.httpMethod == "GET" })
        }
    }

    @Test func uncertainCloseRetainsMarkerAndBlocksNextDispatch() async throws {
        let http = AgentWriteHTTP(), lock = WriteLockFixture(), token = UUID().uuidString
        let preview = try await completionPreview(http, token: token)
        try http.enqueue(currentTask()); try children(http); http.fail()
        let value = await AgentTodoistCloseGateway.perform(preview, token: token, lock: lock,
                                                           writer: AgentTodoistCloser(http: http)) { true }
        #expect(value.status == .uncertain && value.lockRetained && lock.markers[.todoistComplete] != nil)
        let blocked = await AgentTodoistCloseGateway.perform(preview, token: token, lock: lock,
                                                             writer: AgentTodoistCloser(http: http)) { true }
        #expect(blocked.status == .notSent && blocked.lockRetained && http.sent.count == 5)
    }

    @Test func calendarRechecksTargetDuplicateAndPermissionBeforeSingleCommit() throws {
        let target = calendarTarget(), preview = try calendarPreview(target)
        let lock = WriteLockFixture(), writer = CalendarWriterFixture(target)
        writer.alreadyExists = true
        let duplicate = AgentCalendarWriteGateway.perform(preview, lock: lock, writer: writer, authorized: { true }, now: { time })
        #expect(duplicate.status == .notSent && writer.committed.isEmpty && lock.markers.isEmpty)
        writer.alreadyExists = false
        lock.onBegin = { writer.current = nil }
        let changed = AgentCalendarWriteGateway.perform(preview, lock: lock, writer: writer, authorized: { true }, now: { time })
        #expect(changed.status == .notSent && writer.committed.isEmpty && lock.markers.isEmpty)
        writer.current = target
        lock.onBegin = nil
        let verified = AgentCalendarWriteGateway.perform(preview, lock: lock, writer: writer, authorized: { true }, now: { time })
        #expect(verified.status == .confirmed && writer.committed.count == 1 && lock.markers.isEmpty)
        #expect(verified.message.contains("Синхронизация") && verified.message.contains("не проверялась"))
    }

    @Test func calendarUncertainAndLockReleaseFailureAreTruthful() throws {
        let target = calendarTarget(), preview = try calendarPreview(target)
        let lock = WriteLockFixture(), writer = CalendarWriterFixture(target)
        writer.outcome = .uncertain
        let uncertain = AgentCalendarWriteGateway.perform(preview, lock: lock, writer: writer, authorized: { true }, now: { time })
        #expect(uncertain.status == .uncertain && uncertain.lockRetained && writer.committed.count == 1)
        let blocked = AgentCalendarWriteGateway.perform(preview, lock: lock, writer: writer, authorized: { true }, now: { time })
        #expect(blocked.status == .notSent && writer.committed.count == 1 && blocked.lockRetained)
        let other = WriteLockFixture(); other.failRelease = true; writer.outcome = .verified
        let verified = AgentCalendarWriteGateway.perform(preview, lock: other, writer: writer, authorized: { true }, now: { time })
        #expect(verified.status == .confirmed && verified.lockRetained && writer.committed.count == 2)
    }
}
