import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class WriterHTTP: Transport {
    var replies: [Reply] = [], requests: [URLRequest] = []

    func response(id: String = "fixture-target", content: String = "Подготовить доклад", status: Int = 200) throws {
        replies.append(.init(status: status, body: try JSONSerialization.data(withJSONObject: ["id": id, "content": content])))
    }

    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        guard !replies.isEmpty else { throw Failure.interrupted }
        return replies.removeFirst()
    }

    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        throw Failure.denied
    }
}

@MainActor private final class WriterVault: TodoistCreationVault {
    let token = String(repeating: "t", count: 40)
    var allowed = false
    var pending: TodoistCreationTicket?
    var starts = 0, finishes = 0
    var failFinish = false

    func beginTaskCreation() throws -> TodoistCreationTicket {
        starts += 1
        guard allowed else { throw TodoistWriteIssue.optIn }
        guard pending == nil else { throw TodoistWriteIssue.pending }
        let ticket = TodoistCreationTicket(token: token, id: UUID())
        pending = ticket
        return ticket
    }
    func finishTaskCreation(_ ticket: TodoistCreationTicket) throws {
        guard ticket == pending, !failFinish else { throw Failure.storage }
        finishes += 1
        pending = nil
    }
}

@MainActor struct TodoistWriterTests {
    private let command = "Добавь задачу в Todoist: Подготовить доклад"

    @Test func explicitSingleDestinationAndLiteralCase() {
        #expect(TodoistCommand.title(command) == "Подготовить доклад")
        #expect(TodoistCommand.title("Ну добавь в Todoist задачу Проверить макет") == "Проверить макет")
        #expect(TodoistCommand.title("Создай задачу Проверить макет в тудуист") == "Проверить макет")
        for text in [
            "Если добавишь задачу в Todoist: Проверить макет",
            "Добавь задачу в Todoist: Купить чай завтра",
            "Добавь задачу в Todoist: Купить чай и добавь ещё",
            "Добавь задачу в Todoist: Проверить @работа",
            "Добавь задачу в Todoist: API-ключ XXX",
            "Добавь задачу в Todoist: " + String(repeating:"t",count:40),
            "Добавь задачу в Todoist: Проверить сайт https://example.com",
            "Добавь задачу в Todoist: Купить чай?",
            "Удали задачу в Todoist"
        ] {
            #expect(TodoistCommand.matches(text))
            #expect(TodoistCommand.title(text) == nil)
        }
        #expect(!TodoistCommand.matches("Добавь задачу Проверить макет"))
        #expect(!TodoistCommand.matches("Что у меня в Todoist"))
    }

    @Test func optInAndMalformedCommandNeverSend() async {
        let vault = WriterVault(), http = WriterHTTP(), writer = TodoistTaskWriter(http: http)
        let missing = await TodoistChatWrite.perform(command, vault: vault, writer: writer)
        #expect(missing.contains("выключено"))
        #expect(http.requests.isEmpty && vault.pending == nil)
        vault.allowed = true
        let invalid = await TodoistChatWrite.perform("Добавь задачу в Todoist: завтра", vault: vault, writer: writer)
        #expect(invalid.contains("Ничего не отправлено."))
        #expect(http.requests.isEmpty && vault.pending == nil)
    }

    @Test func onePostNarrowEndpointBodyAndConfirmedId() async throws {
        let vault = WriterVault(), http = WriterHTTP(), writer = TodoistTaskWriter(http: http)
        vault.allowed = true
        try http.response()
        let result = await TodoistChatWrite.perform(command, vault: vault, writer: writer)
        #expect(result.contains("Todoist подтвердил"))
        #expect(result.contains("fixture-target"))
        #expect(!result.contains(vault.token))
        #expect(vault.pending == nil && vault.finishes == 1 && http.requests.count == 1)
        let request = try #require(http.requests.first)
        #expect(request.url?.absoluteString == "https://api.todoist.com/api/v1/tasks")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + vault.token)
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: String])
        #expect(json == ["content": "Подготовить доклад"])
    }

    @Test func uncertainNetworkAndMalformedSuccessBlockFuturePost() async throws {
        let vault = WriterVault(), http = WriterHTTP(), writer = TodoistTaskWriter(http: http)
        vault.allowed = true
        let first = await TodoistChatWrite.perform(command, vault: vault, writer: writer)
        #expect(first.contains("Результат отправки в Todoist неизвестен"))
        #expect(vault.pending != nil && http.requests.count == 1 && vault.finishes == 0)
        let retry = await TodoistChatWrite.perform(command, vault: vault, writer: writer)
        #expect(retry.contains("Повторный запрос не отправлен"))
        #expect(http.requests.count == 1)
        // Simulate explicit manual reconciliation, never automatic retry.
        vault.pending = nil
        try http.response(content: "Не совпадает")
        let malformed = await TodoistChatWrite.perform(command, vault: vault, writer: writer)
        #expect(malformed.contains("неизвестен") && vault.pending != nil)
        #expect(http.requests.count == 2)
    }

    @Test func definitiveRejectionClearsMarkerButNoRetry() async throws {
        let vault = WriterVault(), http = WriterHTTP(), writer = TodoistTaskWriter(http: http)
        vault.allowed = true
        try http.response(status: 429)
        let result = await TodoistChatWrite.perform(command, vault: vault, writer: writer)
        #expect(result.contains("лимита") && !result.contains("подтвердил"))
        #expect(vault.pending == nil && vault.finishes == 1 && http.requests.count == 1)
    }

    @Test func successfulResponseAndFailedGateCleanupAreDistinguished() async throws {
        let vault = WriterVault(), http = WriterHTTP(), writer = TodoistTaskWriter(http: http)
        vault.allowed = true; vault.failFinish = true
        try http.response()
        let result = await TodoistChatWrite.perform(command, vault: vault, writer: writer)
        #expect(result.contains("подтвердил") && result.contains("блокировку снять не удалось"))
        #expect(vault.pending != nil && http.requests.count == 1)
    }
}
