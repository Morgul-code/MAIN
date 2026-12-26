import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

package enum TodoistWriteIssue: Error, LocalizedError, Equatable, Sendable {
    case command, optIn, pending, token, unauthorized, quota, rejected, uncertain
    package var errorDescription: String? {
        switch self {
        case .command: "Для создания одной задачи во «Входящих» напишите: Добавь задачу в Todoist: подготовить доклад. Даты, метки и несколько действий пока не поддерживаются. Ничего не отправлено."
        case .optIn: "Создание задач в Todoist выключено. В разделе «Сервисы → Todoist» сохраните ключ и разрешите создание задач. Ничего не отправлено."
        case .pending: "Предыдущая отправка в Todoist не подтверждена. Проверьте «Входящие» в Todoist и снимите блокировку в настройках MAIN. Повторный запрос не отправлен."
        case .token: "Сохранённый ключ Todoist недействителен. Ничего не отправлено."
        case .unauthorized: "Todoist отклонил токен или доступ. Задача не создана."
        case .quota: "Todoist отклонил запрос из-за лимита. Автоматического повтора нет."
        case .rejected: "Todoist отклонил запрос на создание задачи. Ничего не создано."
        case .uncertain: "Результат отправки в Todoist неизвестен. Возможно, задача уже создана. Проверьте «Входящие» в Todoist, прежде чем снять блокировку. MAIN не повторяет запрос автоматически."
        }
    }
    var definitelyRejected: Bool {
        switch self {
        case .token, .command, .unauthorized, .quota, .rejected: true
        default: false
        }
    }
}

struct TodoistCreationTicket: Equatable, Sendable {
    let token: String
    let id: UUID
}

/// Storage gate: a pending marker must survive an ambiguous remote response
/// (including app termination and cancellation). Clear it only after a
/// confirmed response or explicit manual inspection of Todoist.
@MainActor protocol TodoistCreationVault {
    func beginTaskCreation() throws -> TodoistCreationTicket
    func finishTaskCreation(_ ticket: TodoistCreationTicket) throws
}

@MainActor final class TodoistTaskWriter {
    private let http: any Transport
    convenience init() { self.init(http: HTTP()) }
    init(http: any Transport) { self.http = http }

    private struct Body: Encodable { let content: String }
    private struct Created: Decodable { let id: String; let content: String }

    func create(_ title: String, token: String) async throws -> String {
        guard TodoistReader.validToken(token) else { throw TodoistWriteIssue.token }
        guard TodoistCommand.validTitle(title) else { throw TodoistWriteIssue.command }
        var request = URLRequest(url: URL(string: "https://api.todoist.com/api/v1/tasks")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(Body(content: title))
        // Todoist API v1 explicitly ignores X-Request-Id. No blind retries.
        let reply: Reply
        do { reply = try await http.fetch(request) }
        catch { throw TodoistWriteIssue.uncertain }
        switch reply.status {
        case 200: break
        case 400, 404, 422: throw TodoistWriteIssue.rejected
        case 401, 403: throw TodoistWriteIssue.unauthorized
        case 429: throw TodoistWriteIssue.quota
        default: throw TodoistWriteIssue.uncertain
        }
        guard reply.body.count <= 128_000,
              let created = try? JSONDecoder().decode(Created.self, from: reply.body),
              created.content == title,
              (1...100).contains(created.id.utf8.count),
              created.id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 95].contains($0) })
        else { throw TodoistWriteIssue.uncertain }
        return created.id
    }
}

@MainActor package enum TodoistChatWrite {
    static func perform(_ source: String, vault: any TodoistCreationVault, writer: TodoistTaskWriter) async -> String {
        guard let title = TodoistCommand.title(source) else { return TodoistWriteIssue.command.errorDescription! }
        let ticket: TodoistCreationTicket
        do {
            try Task.checkCancellation()
            ticket = try vault.beginTaskCreation()
        } catch {
            return (error as? TodoistWriteIssue)?.errorDescription ??
                "Не удалось открыть безопасное хранилище Todoist. Ничего не отправлено."
        }
        do {
            let id = try await writer.create(title, token: ticket.token)
            do { try vault.finishTaskCreation(ticket) }
            catch {
                return "Todoist подтвердил создание задачи во «Входящих» · ID " + id +
                    ". Локальную блокировку снять не удалось; проверьте Todoist и настройки перед следующей отправкой."
            }
            return "Todoist подтвердил создание задачи во «Входящих» · ID " + id + "."
        } catch {
            let issue = error as? TodoistWriteIssue ?? .uncertain
            if issue.definitelyRejected {
                do { try vault.finishTaskCreation(ticket) }
                catch { return (issue.errorDescription ?? "") + " Локальная блокировка осталась; откройте настройки Todoist." }
            }
            return issue.errorDescription!
        }
    }
}
