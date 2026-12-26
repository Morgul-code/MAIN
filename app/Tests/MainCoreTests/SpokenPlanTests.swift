import Foundation
import MainDomain
import Testing
@testable import MainCore

struct SpokenPlanTests {
    private let now = Date(timeIntervalSince1970: 1_798_237_800)

    @Test(arguments: [
        "Ну слушай завтра мне надо забрать макет добавь это в план на завтра короче",
        "Мэйн, мне нужно забрать макет, внеси это в список дел на завтра.",
        "Добавь в план на завтра забрать макет",
        "Запиши в план на завтра: забрать макет, пожалуйста"
    ])
    func naturalExplicitTask(_ input: String) throws {
        guard case let .propose(operation) = Intent.parse(input, in: [], now: now),
              let draft = operation.data else { Issue.record("Expected explicit local proposal"); return }
        #expect(operation.verb == .createTask && operation.origin == .dialogue)
        #expect(draft.text == "забрать макет" && draft.due == Intent.due("завтра", now: now))
        #expect(draft.booking == nil && draft.audience == nil)
        var dialogue = Conversation()
        guard case .propose = dialogue.interpret(input, records: [], now: now) else {
            Issue.record("Conversation did not reserve explicit plan"); return
        }
        #expect(Conversation.blocksRemote(input))
    }

    @Test(arguments: [
        "Запиши это в план на завтра",
        "Завтра мне надо забрать макет, запиши это как план на сегодня",
        "Добавь в план на завтра забрать макет в 14:00",
        "Мне нужно возможно забрать макет, добавь это как план на завтра"
    ])
    func incompleteOrAmbiguousRequestsClarify(_ input: String) {
        guard case .reply = Intent.parse(input, in: [], now: now) else {
            Issue.record("Expected local clarification"); return
        }
        #expect(Conversation.blocksRemote(input))
    }

    @Test(arguments: [
        "Как лучше составить план на завтра?",
        "Если я скажу «запиши в план на завтра проверить макет», как ты ответишь?",
        "Друг сказал: добавь в план на завтра забрать макет",
        "Не добавляй в план на завтра забрать макет"
    ])
    func notAUserCommand(_ input: String) {
        #expect(Intent.spokenPlan(input, now: now) == nil)
    }

    @Test func shieldScopeUnchanged() throws {
        guard case let .propose(operation) = Intent.parse("Добавь в план на завтра проверить макет", in: [], now: now, deviceOnly: true),
              let draft = operation.data else { Issue.record("Expected device-only proposal"); return }
        #expect(draft.sensitivity == .device && draft.audience == nil)
    }
}
