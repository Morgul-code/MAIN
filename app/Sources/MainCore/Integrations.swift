import Foundation
import MainDomain
import Observation

package enum Capability: String, CaseIterable, Sendable {
    case calendar = "Читать события"
    case mail = "Читать письма"
    case draft = "Готовить ответ"
    case send = "Имитировать отправку"
}

package enum ConnectorHealth: String, Sendable {
    case disabled = "Выключено", fixture = "Симулятор", unavailable = "Недоступно"
}

package struct CalendarItem: Equatable, Sendable {
    package let id: UUID
    package let title: String
    package let start: Date
    package let minutes: Int
}

package struct InboxItem: Equatable, Sendable {
    package let id: UUID
    package let revision: Int
    package let sender, subject, excerpt: String
}

package struct MailPreview: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let account: UUID
    package let source: InboxItem
    package let body: String
    package let issued: Date
    package var expires: Date { issued.addingTimeInterval(60) }
}

package enum MailResult: String, Sendable {
    case simulated = "Симулятор подтвердил операцию. Реальное письмо не отправлялось."
    case unknown = "Подтверждения от симулятора нет. Проверьте статус без повторной отправки."
    case cancelled = "Пробная отправка отменена."
    case denied = "Пробная отправка запрещена."
    case expired = "Время подтверждения истекло."
}

package struct ConnectorAudit: Identifiable, Sendable {
    package let id = UUID()
    package let operation: UUID
    package let at: Date
    package let result: MailResult
}

@MainActor protocol CalendarSource {
    var health: ConnectorHealth { get }
    func read() throws -> CalendarItem
}

@MainActor protocol MailSource {
    var account: UUID { get }
    var health: ConnectorHealth { get }
    func read() throws -> InboxItem
    func prepare(replyingTo item: InboxItem) throws -> String
    func apply(_ approved: MailPreview) async throws -> MailResult
    func status(_ operation: UUID) async throws -> MailResult
}

// No OAuth session, HTTP or system mail/calendar API is available to either fixture.
@MainActor final class FixtureCalendar: CalendarSource {
    var health: ConnectorHealth = .fixture
    var item: CalendarItem
    init(now: Date = Date()) {
        let start = Schedule.day(now, plus: 1).addingTimeInterval(11 * 3600)
        let code = String(format: "%012lld", Int64(start.timeIntervalSince1970))
        item = CalendarItem(id: UUID(uuidString: "fb655171-1048-4304-b995-" + code)!,
                            title: "Семинар по физике", start: start, minutes: 60)
    }
    func read() throws -> CalendarItem {
        guard health == .fixture else { throw DomainError.unavailable }
        return item
    }
}

@MainActor final class FixtureMail: MailSource {
    var account = UUID()
    var health: ConnectorHealth = .fixture
    var item = InboxItem(id: UUID(), revision: 1, sender: "mentor" + "@" + "example.invalid",
                         subject: "Встреча по проекту", excerpt: "Подтвердите участие в обсуждении макета.")
    var loseNextReply = false
    private(set) var operations: [UUID: MailPreview] = [:]
    func read() throws -> InboxItem {
        guard health == .fixture else { throw DomainError.unavailable }
        return item
    }
    func prepare(replyingTo item: InboxItem) throws -> String {
        guard try read() == item else { throw DomainError.conflict }
        return "Здравствуйте! Подтверждаю участие в обсуждении макета."
    }
    func apply(_ approved: MailPreview) async throws -> MailResult {
        guard approved.account == account, approved.source == item,
              item.sender.hasSuffix("@example.invalid"), health == .fixture else { throw DomainError.forbidden }
        if let prior = operations[approved.id], prior != approved { throw DomainError.conflict }
        operations[approved.id] = approved
        if loseNextReply { loseNextReply = false; throw DomainError.unavailable }
        return .simulated
    }
    func status(_ operation: UUID) async throws -> MailResult {
        guard health == .fixture, operations[operation]?.account == account else { return .unknown }
        return .simulated
    }
}

@Observable @MainActor package final class Integrations {
    private let calendar: any CalendarSource
    private let mailbox: any MailSource
    package private(set) var scopes: Set<Capability> = []
    package private(set) var event: CalendarItem?
    package private(set) var message: InboxItem?
    private var account: UUID?
    package private(set) var draft: String?
    package private(set) var pending: MailPreview?
    package private(set) var audit: [ConnectorAudit] = []
    package private(set) var uncertain: UUID?
    private var uncertainAccount: UUID?
    package private(set) var busy = false

    package convenience init() { self.init(calendar: FixtureCalendar(), mailbox: FixtureMail()) }
    init(calendar: any CalendarSource, mailbox: any MailSource) {
        self.calendar = calendar
        self.mailbox = mailbox
    }
    package var calendarHealth: ConnectorHealth { scopes.contains(.calendar) ? calendar.health : .disabled }
    package var mailHealth: ConnectorHealth { scopes.contains(.mail) ? mailbox.health : .disabled }

    package func allow(_ permission: Capability, _ enabled: Bool) {
        guard !busy else { return }
        if enabled {
            guard permission != .draft || scopes.contains(.mail),
                  permission != .send || scopes.isSuperset(of: [.mail, .draft]) else { return }
            scopes.insert(permission)
        } else {
            scopes.remove(permission)
            if permission == .calendar { event = nil; return }
            cancel()
            if permission == .mail { message = nil; account = nil; scopes.remove(.draft) }
            if permission != .send { draft = nil; scopes.remove(.send) }
        }
    }

    package func readCalendar() throws {
        event = nil
        guard scopes.contains(.calendar) else { throw DomainError.forbidden }
        let item = try calendar.read()
        guard calendarHealth == .fixture else { throw DomainError.unavailable }
        event = item
    }

    package func proposeEvent(in workspace: Workspace, now: Date = Date()) throws {
        guard scopes.contains(.calendar), calendarHealth == .fixture, let event else { throw DomainError.forbidden }
        guard try calendar.read() == event, event.start > now else { throw DomainError.conflict }
        var task = Draft(event.title, kind: .task)
        task.category = .education
        task.localContext = false
        task.source = "Calendar · симулятор · " + String(event.id.uuidString.suffix(12))
        task.booking = Booking(event.minutes, start: event.start, type: .fixed)
        try workspace.propose(.init(.createTask, data: task, origin: .integration, target: event.id), now: now)
    }

    package func readMail() throws {
        guard !busy, pending == nil, scopes.contains(.mail) else { throw DomainError.forbidden }
        message = nil
        draft = nil
        account = nil
        let item = try mailbox.read()
        guard mailHealth == .fixture else { throw DomainError.unavailable }
        message = item
        account = mailbox.account
    }

    private func current() throws -> InboxItem {
        guard scopes.isSuperset(of: [.mail, .draft]), let message,
              account == mailbox.account else { throw DomainError.forbidden }
        guard mailHealth == .fixture else { throw DomainError.unavailable }
        guard try mailbox.read() == message else { throw DomainError.conflict }
        return message
    }

    package func prepare() throws {
        guard !busy, pending == nil, uncertain == nil else { throw DomainError.pending }
        draft = try mailbox.prepare(replyingTo: current())
    }

    package func edit(_ text: String) {
        guard !busy, pending == nil, uncertain == nil, draft != nil else { return }
        draft = text
    }

    private func validate(_ body: String) throws -> InboxItem {
        guard scopes.contains(.send), let draft, draft == body else { throw DomainError.forbidden }
        let source = try current()
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              body.utf8.count <= 4000, source.sender.hasSuffix("@example.invalid"),
              source.sender.filter({ $0 == "@" }).count == 1, source.sender.count <= 150,
              source.sender.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.@".contains($0)) }),
              source.subject.count <= 160, !source.subject.contains(where: \.isNewline)
        else { throw DomainError.invalid }
        return source
    }

    @discardableResult package func review(now: Date = Date()) throws -> MailPreview {
        guard !busy, pending == nil, uncertain == nil, let draft else { throw DomainError.pending }
        let source = try validate(draft)
        let preview = MailPreview(id: UUID(), account: mailbox.account, source: source, body: draft, issued: now)
        pending = preview
        return preview
    }

    private func record(_ id: UUID, _ result: MailResult) {
        audit = [ConnectorAudit(operation: id, at: Date(), result: result)] + audit.prefix(49)
    }

    package func cancel() {
        guard let pending else { return }
        self.pending = nil
        record(pending.id, .cancelled)
    }

    @discardableResult package func confirm(_ input: MailPreview, online: Bool, now: Date = Date()) async throws -> MailResult {
        guard !busy, let expected = pending else { throw DomainError.forbidden }
        pending = nil
        do {
            guard expected == input, online, input.account == mailbox.account,
                  try validate(input.body) == input.source else { throw DomainError.forbidden }
            guard input.issued <= now, now < input.expires else { throw DomainError.expired }
        } catch {
            record(expected.id, error as? DomainError == .expired ? .expired : .denied)
            throw error
        }
        busy = true
        defer { busy = false }
        uncertain = input.id
        uncertainAccount = input.account
        let result = (try? await mailbox.apply(input)) ?? .unknown
        guard result == .simulated, mailbox.account == input.account,
              (try? await mailbox.status(input.id)) == .simulated, mailbox.account == input.account
        else { return finish(input.id, result: .unknown) }
        return finish(input.id, result: .simulated)
    }

    @discardableResult package func reconcile() async throws -> MailResult {
        guard !busy, let id = uncertain, scopes.contains(.mail), uncertainAccount == mailbox.account,
              mailHealth == .fixture else { throw DomainError.forbidden }
        busy = true
        defer { busy = false }
        let status = try? await mailbox.status(id)
        return finish(id, result: uncertainAccount == mailbox.account && status == .simulated ? .simulated : .unknown)
    }

    private func finish(_ id: UUID, result: MailResult) -> MailResult {
        if result == .simulated {
            uncertain = nil
            uncertainAccount = nil
            draft = nil
            scopes.remove(.send)
        }
        record(id, result)
        return result
    }
}
