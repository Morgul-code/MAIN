import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct DotExactMemoryTests {
    @Test func exactTitleOrReferenceAndStructuredValuesOnly() throws {
        let f = Examples()
        var course = Draft.entry(.course, title: "Тестовая физика")
        course.course?.parts = [GradePart("Тест", "8", "100")]
        course.course?.rounding = .whole
        let rows = try f.snapshot([course, Draft("Тестовая физика — другие данные")]).records
        #expect(PersonalContext.exactQuery("/сверить Тестовая физика") == "Тестовая физика")
        #expect(PersonalContext.exactQuery("Сверь запись " + Intent.reference(rows[0])) == Intent.reference(rows[0]))
        #expect(PersonalContext.exactQuery("/сверить") == "")
        #expect(PersonalContext.exactQuery("Как дела?") == nil)
        let reply = PersonalContext.exactReply("Тестовая физика", records: rows, usable: rows, mode: .local, audience: nil, now: f.now)
        #expect(reply.answer.contains("8 × 100 %"))
        #expect(reply.answer.contains("Взвешенная сумма 8"))
        #expect(reply.answer.contains("не проверка внешнего источника"))
        #expect(reply.sources.map(\.id) == [rows[0].id])
        let byReference = PersonalContext.exactReply(Intent.reference(rows[0]), records: rows, usable: rows, mode: .local, audience: nil, now: f.now)
        #expect(byReference.answer == reply.answer)
        let partial = PersonalContext.exactReply("физика", records: rows, usable: rows, mode: .local, audience: nil, now: f.now)
        #expect(partial.sources.isEmpty && !partial.answer.contains("8 ×"))
    }

    @Test func duplicateUnavailableExpiredAndCloudPermissionFailClosed() throws {
        let f = Examples()
        var draft = Draft("Синтетическое место")
        draft.review = f.now.addingTimeInterval(30)
        // The real store forbids identical active records of one kind.
        // Two different kinds may legitimately have the same title.
        var other = draft
        other.kind = .preference
        let rows = try f.snapshot([draft, other]).records
        func reply(_ name: String, _ records: [Record], _ usable: [Record], _ mode: Mode = .local,
                   _ audience: String? = nil, _ time: Date = f.now) -> PersonalContext.ExactReply {
            PersonalContext.exactReply(name, records: records, usable: usable, mode: mode, audience: audience, now: time)
        }
        let ref = Intent.reference(rows[0])
        #expect(reply(draft.text, rows, [rows[0]]).sources.isEmpty)
        #expect(reply(ref, rows, [rows[1]]).sources.isEmpty)
        #expect(reply(ref, rows, rows, .local, nil, f.now.addingTimeInterval(31)).sources.isEmpty)
        #expect(reply(ref, rows, rows, .cloud, String(repeating: "a", count: 64)).sources.isEmpty)
        #expect(reply(ref, rows, rows, .demo).sources.isEmpty)
        #expect(reply(ref, rows + rows, rows).sources.isEmpty)
        #expect(reply(ref, rows, rows).sources.map(\.id) == [rows[0].id])
    }
}
