import Foundation
import MainDomain
import Testing
@testable import MainCore

struct AgentMissionTests {
    private let now = Date(timeIntervalSince1970: 1_798_268_400)

    @Test func explicitMissionIngressNeverRoutesToProvider() throws {
        let request = try #require(AgentMissionRequest.parse("/агент подготовь план синтетического проекта"))
        #expect(request.goal == "подготовь план синтетического проекта")
        #expect(AgentMissionRequest.matches("Выполни поручение: проверить макет"))
        #expect(Conversation.blocksRemote("Выполни поручение: проверить макет"))
        #expect(!AgentMissionRequest.matches("Как сделать агентную систему?"))
        #expect(AgentMissionRequest.matches("Создай задачу проверить образец и создай задачу составить список"))
        #expect(!AgentMissionRequest.matches("Создай задачу проверить макет и обновить описание"))
        #expect(!AgentMissionRequest.matches("Создай задачу проверить макет; отправь письмо"))
        #expect(AgentMissionRequest.parse("/агент token: fixture_secret_value") == nil)
        #expect(AgentMissionRequest.matches("/агент token: fixture_secret_value"))
    }

    @Test func actualLiteralCommandsRetainExactFieldsAndRejectPartialPlan() throws {
        let steps = try AgentMissionDraft.literal("Создай задачу проверить макет до завтра; затем создай задачу уточнить схему; запиши заметку: черновая архитектура", now: now)
        #expect(steps.count == 3 && steps[0].title == "проверить макет" && steps[1].title == "уточнить схему")
        let first = try steps[0].draft(grants: Grants(), now: now)
        #expect(first.due == Intent.due("завтра", now: now) && first.sensitivity == .device && !first.localContext && first.audience == nil)
        let note = try steps[2].draft(grants: Grants(), now: now)
        #expect(note.kind == .summary && note.text == "черновая архитектура")
        #expect(throws: AgentMissionIssue.ambiguous) {
            _ = try AgentMissionDraft.literal("Создай задачу проверить макет; отправь письмо адресату", now: now)
        }
    }

    @Test func generatedPlanIsOnlyUnprivilegedTitles() throws {
        let steps = try AgentMissionDraft.generated(#"["Выбрать тему проекта","Описать интерфейс","Проверить синтетический сценарий"]"#)
        #expect(steps.count == 3 && steps.allSatisfy { $0.fromModel && $0.destination == .task && $0.deadline.isEmpty && $0.duration.isEmpty })
        #expect(throws: AgentMissionIssue.malformed) { _ = try AgentMissionDraft.generated(#"[{"action":"delete","target":"all"}]"#) }
        #expect(throws: AgentMissionIssue.malformed) { _ = try AgentMissionDraft.generated(#"["Написать тест","Написать тест"]"#) }
        #expect(throws: AgentMissionIssue.malformed) { _ = try AgentMissionDraft.generated(#"["token: fixture_123456"]"#) }
        #expect(throws: AgentMissionIssue.malformed) { _ = try AgentMissionDraft.generated(#"["A1","A2","A3","A4","A5","A6","A7"]"#) }
    }

    @Test func ownerSelectedEventNeedsActualTimeAndDuration() throws {
        var step = AgentMissionStep(title: "Синтетическая встреча", destination: .event)
        step.start = "завтра в 15:00"
        #expect(throws: ThoughtInboxIssue.duration) { _ = try step.draft(grants: Grants(), now: now) }
        step.duration = "45"
        let draft = try step.draft(grants: Grants(), now: now)
        #expect(draft.booking?.fixed == true && draft.booking?.minutes == 45 && draft.sensitivity == .device)
        var grants = Grants(); grants.tasks = false
        #expect(throws: ThoughtInboxIssue.grants) { _ = try step.draft(grants: grants, now: now) }
    }
    @Test func typedToolPlanAllowsOnlyLocalTasksAndOneExplicitProjectDraft() throws {
        let request = try #require(AgentMissionRequest.parse("Создай проект Синтетический проект и создай задачу проверить образец"))
        #expect(request.executeRequested)
        let literal = try AgentMissionDraft.literalPlan(request.goal, now: now)
        #expect(literal.projectTitle == "Синтетический проект" && literal.steps.first?.title == "проверить образец")
        let generated = try AgentMissionDraft.generatedPlan(#"[{"tool":"create_project","title":"Синтетический проект"},{"tool":"create_task","title":"Заполнить макет"}]"#)
        #expect(generated.projectTitle == "Синтетический проект" && generated.steps.count == 1)
        #expect(throws: AgentMissionIssue.malformed) { _ = try AgentMissionDraft.generatedPlan(#"[{"tool":"send_mail","title":"Письмо"}]"#) }
        #expect(throws: AgentMissionIssue.malformed) { _ = try AgentMissionDraft.generatedPlan(#"[{"tool":"create_task","tool":"create_project","title":"Тест"}]"#) }
        #expect(throws: AgentMissionIssue.malformed) { _ = try AgentMissionDraft.generatedPlan(#"[{"tool":"create_project","title":"A1"},{"tool":"create_project","title":"A2"}]"#) }
        #expect(AgentMissionRequest.parse("Создай проект") == nil)
    }

    @Test func currentAppCapabilityQuestionsStayLocalAndOrdinaryChatDoesNot() {
        #expect(AppCapabilitiesQuery.match("Ты научился обращаться к приложению") == .application)
        #expect(AppCapabilitiesQuery.match("Я разрешил тебе доступ к файлам оно проверь ты можешь изменять задачи") == .tasks)
        #expect(Conversation.blocksRemote("Ты научился обращаться к приложению"))
        #expect(AppCapabilitiesQuery.match("Какая самая мощная модель от Google?") == nil)
        #expect(AppCapabilitiesQuery.match("Я хочу чай сделать") == nil)
        #expect(AppCapabilitiesQuery.match("Создай задачу проверить макет") == nil)
        let task = SimpleTaskCommand.draft("Сохрани задачу что я собираюсь решить алгоритмическую задачу", now: now)
        #expect(task?.text == "решить алгоритмическую задачу")
    }

}
