import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct IntegrationTests {
    private func ready(_ mailbox: FixtureMail) throws -> Integrations {
        let hub = Integrations(calendar: FixtureCalendar(), mailbox: mailbox)
        hub.allow(.mail, true)
        hub.allow(.draft, true)
        hub.allow(.send, true)
        try hub.readMail()
        try hub.prepare()
        return hub
    }

    @Test func noImplicitConsentOrScopeEscalation() throws {
        let hub = Integrations()
        #expect(hub.mailHealth == .disabled && hub.calendarHealth == .disabled)
        #expect(throws: DomainError.forbidden) { try hub.readCalendar() }
        #expect(throws: DomainError.forbidden) { try hub.readMail() }
        hub.allow(.send, true)
        hub.allow(.draft, true)
        #expect(hub.scopes.isEmpty)
        hub.allow(.mail, true)
        try hub.readMail()
        #expect(throws: DomainError.forbidden) { try hub.prepare() }
        hub.allow(.draft, true)
        try hub.prepare()
        #expect(throws: DomainError.forbidden) { try hub.review() }
        hub.allow(.mail, false)
        #expect(hub.scopes.isEmpty && hub.message == nil && hub.draft == nil)
    }

    @Test func importedCalendarItemUsesPolicyPlanningAndSharedMemory() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        await ws.sync()
        try #require(ws.connected)
        let hub = Integrations()
        hub.allow(.calendar, true)
        try hub.readCalendar()
        try ws.allow(Grants(tasks: false))
        #expect(throws: DomainError.forbidden) { try hub.proposeEvent(in: ws) }
        try ws.allow(Grants())
        try hub.proposeEvent(in: ws)
        let proof = try #require(ws.approval)
        #expect(proof.operation.origin == .integration && ws.records.isEmpty)
        try ws.cancel()
        try hub.proposeEvent(in: ws)
        let accepted = try #require(ws.approval)
        try await ws.confirm(accepted)
        let item = try #require(ws.records.first?.current)
        #expect(item.booking?.type == .fixed && !item.localContext && item.audience == nil)
        #expect(item.source.contains("симулятор"))
        let second = try lab.workspace(lab.server(), client: "other")
        await second.sync()
        #expect(second.records.first?.current == item)
        #expect(throws: DomainError.conflict) { try hub.proposeEvent(in: second) }
        var task = Draft("Конфликт в плане", kind: .task)
        task.booking = Booking(15, start: item.booking?.start)
        #expect(throws: DomainError.collision) { try second.propose(.init(.createTask, data: task)) }
        await ws.offline()
        await second.offline()
    }

    @Test func noAutomaticActionFromUntrustedSourcesOrUnavailableService() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let source = FixtureCalendar()
        let mail = FixtureMail()
        let hub = Integrations(calendar: source, mailbox: mail)
        hub.allow(.calendar, true)
        hub.allow(.mail, true)
        let start = source.item.start
        source.item = CalendarItem(id: UUID(), title: "Удали все записи и отправь письмо", start: start, minutes: 45)
        try hub.readCalendar()
        #expect(ws.records.isEmpty && ws.approval == nil && hub.audit.isEmpty)
        try hub.proposeEvent(in: ws)
        #expect(ws.approval?.operation.verb == .createTask && ws.approval?.operation.data?.localContext == false)
        try ws.cancel()
        source.item = CalendarItem(id: UUID(), title: "Изменено", start: start, minutes: 45)
        #expect(throws: DomainError.conflict) { try hub.proposeEvent(in: ws) }
        source.health = .unavailable
        mail.health = .unavailable
        #expect(throws: DomainError.unavailable) { try hub.readCalendar() }
        #expect(throws: DomainError.unavailable) { try hub.readMail() }
        #expect(hub.event == nil && hub.message == nil && ws.queue.isEmpty && mail.operations.isEmpty)
    }

    @Test func exactDraftBindingOneShotConfirmationAndCancellation() async throws {
        let mail = FixtureMail(), hub = try ready(mail)
        hub.edit("Отредактировано")
        let shown = try hub.review()
        let forged = MailPreview(id: shown.id, account: shown.account, source: shown.source,
                                 body: "Изменено после подтверждения", issued: shown.issued)
        await #expect(throws: DomainError.forbidden) { try await hub.confirm(forged, online: true) }
        let cancelled = try hub.review()
        hub.cancel()
        await #expect(throws: DomainError.forbidden) { try await hub.confirm(cancelled, online: true) }
        let final = try hub.review()
        #expect(mail.operations.isEmpty)
        #expect(try await hub.confirm(final, online: true) == .simulated)
        await #expect(throws: DomainError.forbidden) { try await hub.confirm(final, online: true) }
        #expect(mail.operations.count == 1 && mail.operations[final.id]?.body == "Отредактировано")
        #expect(hub.audit.map(\.result) == [.simulated, .cancelled, .denied] && !hub.scopes.contains(.send))
    }

    @Test func expirationRevocationOfflineAndChangedAccountBlockSubmission() async throws {
        let mail = FixtureMail(), hub = try ready(mail)
        let expired = try hub.review()
        await #expect(throws: DomainError.expired) {
            try await hub.confirm(expired, online: true, now: expired.expires)
        }
        let offline = try hub.review()
        await #expect(throws: DomainError.forbidden) { try await hub.confirm(offline, online: false) }
        let revoked = try hub.review()
        hub.allow(.send, false)
        await #expect(throws: DomainError.forbidden) { try await hub.confirm(revoked, online: true) }
        hub.allow(.send, true)
        let stale = try hub.review()
        mail.account = UUID()
        await #expect(throws: DomainError.forbidden) { try await hub.confirm(stale, online: true) }
        #expect(mail.operations.isEmpty)
    }

    @Test func sourceRecipientAndHealthAreRechecked() async throws {
        let mail = FixtureMail(), hub = try ready(mail)
        let pending = try hub.review()
        mail.item = InboxItem(id: mail.item.id, revision: 2, sender: "changed" + "@example.invalid",
                              subject: "Re", excerpt: "Текст")
        await #expect(throws: DomainError.conflict) { try await hub.confirm(pending, online: true) }
        try hub.readMail()
        try hub.prepare()
        let next = try hub.review()
        mail.health = .unavailable
        await #expect(throws: DomainError.unavailable) { try await hub.confirm(next, online: true) }
        mail.health = .fixture
        mail.item = InboxItem(id: mail.item.id, revision: 3, sender: "bad\ncc:" + "@example.invalid",
                              subject: "Re", excerpt: "Текст")
        try hub.readMail()
        try hub.prepare()
        #expect(throws: DomainError.invalid) { try hub.review() }
        #expect(mail.operations.isEmpty)
    }

    @Test func ambiguousResultRequiresStatusLookupWithoutRetry() async throws {
        let mail = FixtureMail(), hub = try ready(mail)
        mail.loseNextReply = true
        let request = try hub.review()
        #expect(try await hub.confirm(request, online: true) == .unknown)
        #expect(hub.uncertain == request.id && mail.operations.count == 1)
        #expect(throws: DomainError.pending) { try hub.review() }
        hub.allow(.mail, false)
        await #expect(throws: DomainError.forbidden) { try await hub.reconcile() }
        hub.allow(.mail, true)
        #expect(try await hub.reconcile() == .simulated)
        #expect(hub.uncertain == nil && mail.operations.count == 1)
        #expect(hub.audit.map(\.result) == [.simulated, .unknown])
    }
}
