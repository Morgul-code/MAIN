import Foundation
import Testing
@testable import MainCore

struct AttentionDigestTests {
    @Test func explicitLocalCommandsAndUnknownStates() {
        #expect(AttentionDigest.matches("/внимание"))
        #expect(AttentionDigest.requestsRefresh("/ВНИМАНИЕ обновить"))
        #expect(!AttentionDigest.matches("Что значит внимание?"))
        let empty = AttentionAssessment(groups: [], processedIDs: [])
        #expect(AttentionDigest.render(status: .disabled, pending: 0, assessment: empty).contains("выключено"))
        #expect(AttentionDigest.render(status: .idle, pending: 0, assessment: empty).contains("ещё не обработан"))
        #expect(AttentionDigest.render(status: .failed, pending: 0, assessment: empty).contains("устаревшими"))
        #expect(AttentionDigest.render(status: .ready, pending: 0, assessment: empty).contains("не означает"))
    }

    @Test func digestShowsBoundedReasonsWithoutOpaqueIDs() {
        let id = UUID()
        let group = AttentionGroup(eventIDs: [id], reasons: [.overdue, .important], level: .urgent, needsThought: true, suggestNotification: true)
        let assessment = AttentionAssessment(groups: Array(repeating: group, count: 8), processedIDs: [id])
        let text = AttentionDigest.render(status: .ready, pending: 8, assessment: assessment)
        #expect(text.contains("срочных групп: 8") && text.contains("Срок просрочен"))
        #expect(text.components(separatedBy: "• ").count == 7)
        #expect(!text.contains(id.uuidString))
        #expect(text.contains("Следующий шаг") && text.contains("срок"))
        #expect(text.contains("не отправлено модели"))
    }
}
