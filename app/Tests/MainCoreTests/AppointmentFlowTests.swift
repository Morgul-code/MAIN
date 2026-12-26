import Foundation
import MainDomain
import Testing
@testable import MainCore

struct AppointmentFlowTests {
    @Test func spokenAppointmentCollectsAsymmetricTravelWithoutGuessing() throws {
        let f = Examples()
        var conversation = Conversation()
        let input = "Хорошо давай проверим например в среду я хочу сходить на занятие в 18:00 по испанскому"
        guard case let .reply(first) = conversation.interpret(input, records: [], now: f.now) else {
            Issue.record("Expected draft clarification, not cloud advice"); return
        }
        #expect(first.contains("Черновик") && first.contains("18:00") && first.contains("Пока ничего не сохранено"))
        guard case let .reply(second) = conversation.interpret("Так до школы я буду добираться минут 12 наверное само занятие продлится где-то 01:30", records: [], now: f.now.addingTimeInterval(10)) else {
            Issue.record("Return travel should remain unknown"); return
        }
        #expect(second.contains("сколько минут обратно") && !second.contains("сколько длится"))
        guard case let .propose(op) = conversation.interpret("Ну давай в 19:50 ладно", records: [], now: f.now.addingTimeInterval(20)),
            let d = op.data, let b = d.booking else {
            Issue.record("Expected genuine reviewed event"); return
        }
        #expect(op.verb == .createTask && b.fixed && b.minutes == 90)
        #expect(b.travel == 12 && b.travelBack == 20)
        #expect(b.start.map(Planner.time) == "18:00" && b.end.map(Planner.time) == "19:30")
        #expect(b.reason.contains("17:48") && b.reason.contains("19:50"))
        #expect(d.text.contains("занятие") && d.text.contains("испанскому"))
    }

    @Test func cancelledOrExpiredDraftDoesNotUseLaterConversation() {
        let f = Examples(); var conversation = Conversation()
        _ = conversation.interpret("В пятницу я хочу сходить на лекцию в 12:00", records: [], now: f.now)
        guard case .reply = conversation.interpret("Отмена", records: [], now: f.now) else { Issue.record("Expected cancellation"); return }
        guard case .chat = conversation.interpret("40 минут", records: [], now: f.now) else { Issue.record("Stale appointment reused"); return }
        _ = conversation.interpret("В пятницу я хочу сходить на лекцию в 12:00", records: [], now: f.now)
        guard case .chat = conversation.interpret("40 минут", records: [], now: f.now.addingTimeInterval(601)) else {
            Issue.record("Expired appointment reused"); return
        }
        #expect(AppointmentDraft.begin("Допустим я хочу сходить на занятие в среду в 18:00", now: f.now) == nil)
    }

    @Test func futureFactIsLiteralDeviceOnlyAndNotAnEvent() throws {
        let f = Examples(); var c = Conversation()
        let text = "Ну вот пускай как факт будет что когда я вернусь из отпуска после 15 апреля я буду заниматься языком в 8 вечера"
        guard case let .propose(op) = c.interpret(text, records: [], now: f.now), let d = op.data else {
            Issue.record("Expected a literal local memory"); return
        }
        #expect(d.kind == .fact && d.sensitivity == .device && d.confidence == .reported && d.booking == nil)
        #expect(d.text == "когда я вернусь из отпуска после 15 апреля я буду заниматься языком в 8 вечера")
        #expect(Conversation.blocksRemote(text))
        #expect(NaturalFactRequest.matches("Пусть как факт будет что мой пароль секретный"))
        #expect(NaturalFactRequest.extract("Пусть как факт будет что мой пароль секретный") == nil)
    }

    @Test func asymmetricTravelReservedCorrectlyAndLegacyDecodes() throws {
        let f = Examples()
        var event = Booking(60, start: f.at(18), type: .fixed)
        event.travel = 10; event.returnTravel = 20
        var adjacent = Booking(30, start: f.at(19, 25), type: .fixed)
        adjacent.travel = 5; adjacent.returnTravel = 0
        #expect(!Schedule.overlaps(event, adjacent, gap: 0))
        adjacent.start = f.at(19, 24)
        #expect(Schedule.overlaps(event, adjacent, gap: 0) && Schedule.overlaps(adjacent, event, gap: 0))
        var done = Draft("Синтетическое занятие", kind: .task); done.booking = event; done.done = true
        #expect(Schedule.returning(done, now: f.at(19, 19), gap: 0) != nil)
        #expect(Schedule.returning(done, now: f.at(19, 20), gap: 0) == nil)
        let old = try JSONSerialization.data(withJSONObject: ["minutes": 60, "travel": 15, "type": BlockType.flexible.rawValue, "reason": ""])
        let legacy = try JSONDecoder().decode(Booking.self, from: old)
        #expect(legacy.returnTravel == nil && legacy.travelBack == 15)
        let replay = try JSONDecoder().decode(Booking.self, from: JSONEncoder().encode(event))
        #expect(replay.returnTravel == 20 && replay == event)
    }
}
