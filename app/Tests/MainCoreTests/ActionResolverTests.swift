import Foundation
import MainDomain
import Testing
@testable import MainCore

struct ActionResolverTests {
    private func json(_ kind: String, _ title: String, date: String = "", replacement: String = "", duration: String = "") throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: ["action": kind, "title": title, "date": date, "replacement": replacement, "duration": duration]), as: UTF8.self)
    }

    @Test func modelSelectsLiteralTaskArgumentsAndNoIdentity() throws {
        let f = Examples()
        let source = "Слушай, давай добавим в список дел проверить чертёж до завтра, 40 минут"
        let request = try #require(ActionRequest.classify(source))
        #expect(request.kind == .createTask && Conversation.blocksRemote(source))
        let raw = try json("create_task", "проверить чертёж", date: "завтра", duration: "40 минут")
        guard case let .propose(op) = ActionResolver.resolve(raw, request: request, records: [], confidential: false, now: f.now),
              let data = op.data else { Issue.record("Expected proposal"); return }
        #expect(op.origin == .model && op.verb == .createTask && op.expected == 0)
        #expect(data.text == "проверить чертёж" && data.booking?.minutes == 40)
        #expect(data.due == Intent.due("завтра", now: f.now) && data.audience == nil && !data.localContext)
    }

    @Test func localRecordRevisionForConfirmedEdits() throws {
        let f = Examples(), rows = try f.snapshot([Draft("Проверить макет", kind: .task)]).records
        for (source, raw, expected): (String, String, String) in [
            ("Слушай отметь задачу Проверить макет выполненной", try json("complete_task", "Проверить макет"), "done"),
            ("Давай перенесем задачу Проверить макет на завтра", try json("move_task", "Проверить макет", date: "завтра"), "move"),
            ("Мэйн переименуй задачу Проверить макет в Проверить схему", try json("rename_task", "Проверить макет", replacement: "Проверить схему"), "rename")
        ] {
            let request = try #require(ActionRequest.classify(source))
            guard case let .propose(op) = ActionResolver.resolve(raw, request: request, records: rows, confidential: false, now: f.now),
                  let data = op.data else { Issue.record("Expected exact local edit"); continue }
            #expect(op.target == rows[0].id && op.expected == rows[0].revision && op.verb == .editTask)
            switch expected {
            case "done": #expect(data.done && data.text == "Проверить макет")
            case "move": #expect(data.due == Intent.due("завтра", now: f.now) && !data.done)
            default: #expect(data.text == "Проверить схему" && !data.done)
            }
        }
    }

    @Test func localOnlyMemoryProposal() throws {
        let request = try #require(ActionRequest.classify("Сохрани в памяти, что я предпочитаю короткие встречи"))
        guard case let .propose(op) = ActionResolver.resolve(try json("remember", "я предпочитаю короткие встречи"),
                          request: request, records: [], confidential: false), let data = op.data else {
            Issue.record("Expected memory proposal"); return
        }
        #expect(op.verb == .remember && data.sensitivity == .device && data.audience == nil && !data.localContext)
    }

    @Test func rejectFabricationAmbiguityAndWrongAction() throws {
        let f = Examples(), source = "Слушай добавим в список дел проверить макет завтра"
        let request = try #require(ActionRequest.classify(source))
        let inputs = [
            try json("create_task", "купить подарок", date: "завтра"),
            try json("create_task", "проверить макет", date: "послезавтра"),
            try json("create_task", "проверить макет"),
            try json("create_task", "роверить макет", date: "завтра"),
            try json("complete_task", "проверить макет", date: "завтра"),
            try json("create_task", "проверить макет", date: "завтра", duration: "40 минут"),
            #"{"action":"create_task","title":"проверить макет","date":"завтра","replacement":"","duration":"","scope":"cloud"}"#
        ]
        for raw in inputs {
            guard case .reply = ActionResolver.resolve(raw, request: request, records: [], confidential: false, now: f.now) else {
                Issue.record("Fabricated action accepted"); continue
            }
        }
        let edit = try #require(ActionRequest.classify("Мэйн отметь задачу Проверить макет"))
        let data = try json("complete_task", "Проверить макет")
        let rows = try f.snapshot([Draft("Проверить макет", kind: .task)]).records
        for unavailable in [[], rows + rows] {
            guard case .reply = ActionResolver.resolve(data, request: edit, records: unavailable, confidential: false) else {
                Issue.record("Nonunique or missing target accepted"); continue
            }
        }
        guard case .reply = ActionResolver.resolve(data, request: edit, records: rows, confidential: true) else {
            Issue.record("Shield target escaped"); return
        }
    }

    @Test func classificationHasNoImplicitActionAuthority() {
        for input in ["Не добавь задачу в план", "Друг сказал: добавь задачу в план", "Объясни пример: добавь задачу в план",
                      "Что значит планирование?", "Как составить план?", "Задача выполнена?"] {
            #expect(ActionRequest.classify(input) == nil)
        }
        #expect(ActionRequest.classify("Добавь задачу и перенеси задачу")?.kind == .clarify)
        #expect(ActionRequest.classify("Сохрани пароль в памяти")?.kind == .clarify)
        #expect(ActionRequest.classify("Отметь задачу А, а не задачу Б")?.kind == .clarify)
    }
}
