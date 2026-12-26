import Foundation
import MainDomain
import Testing
@testable import MainCore

struct ThoughtInboxTests {
    private var now: Date { Intent.due("2027-01-09 12:00", now: Date())! }

    @Test func explicitCapturePreservesLiteralAndOrdinaryConversationIsNotCaptured() throws {
        let examples = [
            ("/мысль Исследовать синтетический способ", "Исследовать синтетический способ"),
            ("Запиши мысль: предложить другой вариант", "предложить другой вариант"),
            ("Запиши в инбокс мыслей: обещал проверить макет", "обещал проверить макет"),
            ("Ну сохрани эту идею в инбокс: проверить другой подход", "проверить другой подход"),
            ("В инбокс мыслей: встреча завтра в 15:00", "встреча завтра в 15:00"),
            ("Инбокс мыслей: идея для макета", "идея для макета"),
            ("/инбокс", ""), ("Инбокс мыслей", "")
        ]
        for (command, text) in examples {
            #expect(ThoughtCaptureCommand.matches(command), "\(command)")
            let request = try #require(ThoughtCaptureCommand.request(command, now: now))
            #expect(request.text == text && request.capturedAt == now)
        }
        for ordinary in ["Что такое инбокс мыслей?", "Я думаю над новой идеей", "Инбокс мыслей как работает?", "Надо сделать чертёж", "Покажи мои задачи"] {
            #expect(!ThoughtCaptureCommand.matches(ordinary), "\(ordinary)")
            #expect(ThoughtCaptureCommand.request(ordinary, now: now) == nil)
        }
        for malformed in ["Скажи, что значит /мысль", "Если кто-то скажет запиши в инбокс: текст", "/мысль " + String(repeating: "а", count: 1250)] {
            #expect(ThoughtCaptureCommand.matches(malformed))
            #expect(ThoughtCaptureCommand.request(malformed, now: now) == nil)
        }
    }

    @Test func recommendationsDoNotChooseAutomaticallyOrTurnHypothesesIntoTasks() throws {
        let examples: [(String, ThoughtDestination)] = [
            ("Идея: создать тестовую схему", .note),
            ("Возможно, завтра пойду на встречу", .note),
            ("Обещал проверить макет до завтра", .task),
            ("Нужно проверить эскиз перед встречей завтра", .task),
            ("Встреча завтра в 16:00", .event),
            ("Собеседование", .event),
            ("Наблюдение по макету", .note)
        ]
        for (text, destination) in examples {
            let form = ThoughtInboxForm(.init(text: text, capturedAt: now))
            #expect(form.suggestion.destination == destination, "\(text)")
            #expect(form.destination == nil && form.deadline.isEmpty && form.start.isEmpty && form.duration.isEmpty)
            #expect(throws: ThoughtInboxIssue.choose) { try form.makeDraft(grants: Grants(), now: now) }
        }
    }

    @Test func taskUsesExplicitDeadlineAndLocalOnlyNoBooking() throws {
        let source = "Обещал проверить синтетический макет до завтра в 17:00"
        var form = ThoughtInboxForm(.init(text: source, capturedAt: now))
        form.choose(.task)
        #expect(form.deadline == "завтра в 17:00")
        let draft = try form.makeDraft(grants: Grants(), now: now)
        #expect(draft.text == source && draft.due == Intent.due("завтра 17:00", now: now))
        #expect(draft.booking == nil && draft.kind == .task && draft.sensitivity == .device && draft.audience == nil && !draft.localContext)
        form.deadline = ""
        #expect(try form.makeDraft(grants: Grants(), now: now).due == nil)
        form.deadline = "когда-нибудь"
        #expect(throws: ThoughtInboxIssue.deadline) { try form.makeDraft(grants: Grants(), now: now) }
        var ambiguous = ThoughtInboxForm(.init(text: "Проверить до завтра или до 2027-01-11", capturedAt: now))
        ambiguous.choose(.task)
        #expect(ambiguous.deadline.isEmpty)
    }

    @Test func eventRequiresExplicitFutureTimeAndDuration() throws {
        var form = ThoughtInboxForm(.init(text: "Встреча завтра в 16:00", capturedAt: now))
        form.choose(.event)
        #expect(form.start == "завтра в 16:00")
        #expect(form.duration.isEmpty && form.deadline.isEmpty)
        #expect(throws: ThoughtInboxIssue.duration) { try form.makeDraft(grants: Grants(), now: now) }
        form.duration = "45"
        form.travelOut = "15"; form.travelBack = "20"
        let draft = try form.makeDraft(grants: Grants(), now: now)
        #expect(draft.kind == .task && draft.due == nil && draft.booking?.fixed == true)
        #expect(draft.booking?.start == Intent.due("завтра 16:00", now: now))
        #expect(draft.booking?.minutes == 45 && draft.booking?.travel == 15 && draft.booking?.travelBack == 20)
        #expect(draft.sensitivity == .device && draft.audience == nil)
        form.start = "завтра"
        #expect(throws: ThoughtInboxIssue.start) { try form.makeDraft(grants: Grants(), now: now) }
        form.start = "сегодня в 09:00"
        #expect(throws: ThoughtInboxIssue.start) { try form.makeDraft(grants: Grants(), now: now) }
        form.start = "завтра в 16:00"; form.duration = "весь день"
        #expect(throws: ThoughtInboxIssue.duration) { try form.makeDraft(grants: Grants(), now: now) }
        var explicit = ThoughtInboxForm(.init(text: "Встреча завтра в 15:00 длится 30 минут", capturedAt: now))
        explicit.choose(.event)
        #expect(explicit.start == "завтра в 15:00" && explicit.duration == "30")
    }

    @Test func noteAndGrantsPrivacyAndValidation() throws {
        let source = "Идея: синтетический эскиз\nможет быть полезен"
        var form = ThoughtInboxForm(.init(text: source, capturedAt: now))
        form.choose(.note)
        form.deadline = "завтра"; form.start = "сегодня 14:00"; form.duration = "30"
        let note = try form.makeDraft(grants: Grants(), now: now)
        #expect(note.kind == .summary && note.text == source && note.confidence == .reported && note.due == nil && note.booking == nil)
        #expect(note.sensitivity == .device && note.audience == nil && !note.localContext)
        form.allowLocalContext = true
        #expect(try form.makeDraft(grants: Grants(), now: now).localContext)
        #expect(throws: ThoughtInboxIssue.grants) { try form.makeDraft(grants: Grants(memory: false), now: now) }
        form.category = .projects
        var grants = Grants(); grants.blockedWrites = [.projects]
        #expect(throws: ThoughtInboxIssue.grants) { try form.makeDraft(grants: grants, now: now) }
        form.text = "token: synthetic-fixture-not-a-real-token"
        #expect(throws: ThoughtInboxIssue.secret) { try form.makeDraft(grants: Grants(), now: now) }
        form.text = String(repeating: "а", count: 181); form.choose(.task)
        #expect(throws: ThoughtInboxIssue.length) { try form.makeDraft(grants: Grants(), now: now) }
        form.text = "Проверить макет"; form.deadline = ""
        #expect(throws: ThoughtInboxIssue.grants) { try form.makeDraft(grants: Grants(tasks: false), now: now) }
    }
}
