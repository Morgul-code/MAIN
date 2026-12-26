import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Reuse the existing personal-token create opt-in, durable creation ticket
/// and exact Inbox POST. This gateway adds an immutable reviewed payload,
/// credential binding, cancellation guard and truthful typed result.
@MainActor enum AgentTodoistCreateGateway {
    static func perform(_ review: AgentServiceWritePreview,
                        vault: any TodoistCreationVault,
                        writer: TodoistTaskWriter,
                        authorized: @escaping @MainActor (String) -> Bool) async -> AgentServiceWriteReceipt {
        func answer(_ status: AgentServiceWriteStatus, _ message: String, reference: String? = nil,
                    retained: Bool = false) -> AgentServiceWriteReceipt {
            .init(preview: review, status: status, message: message, reference: reference, lockRetained: retained)
        }
        guard case .todoistCreate(let title) = review.payload,
              TodoistCommand.validTitle(title), !Attachment.suspect(title), !Task.isCancelled else {
            return answer(.notSent, "Некорректная или отменённая команда. Запрос не отправлен.")
        }
        let ticket: TodoistCreationTicket
        do {
            // Existing narrow allow-create setting and durable pending item.
            ticket = try vault.beginTaskCreation()
        } catch {
            let issue = error as? TodoistWriteIssue
            return answer(.notSent, issue?.errorDescription ?? "Хранилище Todoist недоступно. Запрос не отправлен.",
                          retained: issue == .pending)
        }
        func release() -> Bool {
            do { try vault.finishTaskCreation(ticket); return true }
            catch { return false }
        }
        guard !Task.isCancelled, authorized(ticket.token) else {
            let released = release()
            return answer(.notSent, "Аккаунт, разрешение или подтверждение изменились. Запрос не отправлен." +
                          (released ? "" : " Локальная блокировка осталась."), retained: !released)
        }
        do {
            let id = try await writer.create(title, token: ticket.token)
            let released = release()
            return answer(.confirmed, "Todoist подтвердил создание одной задачи во «Входящих»." +
                          (released ? "" : " Локальную блокировку снять не удалось; сначала проверь Todoist."),
                          reference: id, retained: !released)
        } catch {
            let issue = error as? TodoistWriteIssue ?? .uncertain
            if issue.definitelyRejected {
                let released = release()
                let status: AgentServiceWriteStatus = issue == .token || issue == .command ? .notSent : .rejected
                return answer(status, (issue.errorDescription ?? "Запрос отклонён.") +
                              (released ? "" : " Локальная блокировка осталась."), retained: !released)
            }
            return answer(.uncertain, TodoistWriteIssue.uncertain.errorDescription!, retained: true)
        }
    }
}

private enum AgentTodoistCloseIssue: Error, Equatable {
    case unavailable, rejected, changed, unsupportedTask, cancelled, uncertain
}

/// The official Todoist v1 close endpoint also closes subtasks and advances
/// recurring tasks. This adapter excludes both cases, re-reads the exact
/// active task revision and children before POST, and never retries.
@MainActor package final class AgentTodoistCloser {
    private let http: any Transport
    package convenience init() { self.init(http: HTTP()) }
    init(http: any Transport) { self.http = http }

    private struct TaskRow: Decodable {
        struct Due: Decodable { let date: String; let is_recurring: Bool }
        let id, content, user_id, project_id, updated_at: String
        let parent_id: String?
        let due: Due?
        let checked, is_deleted: Bool
        let completed_at: String?
    }
    private struct Children: Decodable {
        struct Child: Decodable { let id: String }
        let results: [Child]
        let next_cursor: String?
    }

    private func request(path: String, method: String, token: String,
                         query: [URLQueryItem] = []) -> URLRequest {
        var url = URLComponents(string: "https://api.todoist.com/api/v1/" + path)!
        if !query.isEmpty { url.queryItems = query }
        var req = URLRequest(url: url.url!, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return req
    }

    private func read(_ request: URLRequest, max: Int) async throws -> Data {
        try Task.checkCancellation()
        let reply: Reply
        do { reply = try await http.fetch(request) }
        catch is CancellationError { throw CancellationError() }
        catch { throw AgentTodoistCloseIssue.unavailable }
        try Task.checkCancellation()
        switch reply.status {
        case 200: break
        case 400, 404, 422: throw AgentTodoistCloseIssue.changed
        default: throw AgentTodoistCloseIssue.unavailable
        }
        guard reply.body.count <= max else { throw AgentTodoistCloseIssue.unavailable }
        return reply.body
    }

    /// The UI passes one real list row which the owner selected. No arbitrary
    /// search parameters or model-supplied target IDs are accepted.
    package func inspect(_ candidate: TodoistTask, token: String) async throws -> AgentTodoistCompletionTarget {
        guard !candidate.recurring else { throw AgentServiceWriteIssue.unsupportedTask }
        do { return try await inspect(id: candidate.id, title: candidate.title, token: token) }
        catch AgentTodoistCloseIssue.unsupportedTask { throw AgentServiceWriteIssue.unsupportedTask }
        catch AgentTodoistCloseIssue.changed { throw AgentServiceWriteIssue.changed }
        catch is CancellationError { throw CancellationError() }
        catch { throw AgentServiceWriteIssue.disconnected }
    }

    private func inspect(id: String, title: String, token: String) async throws -> AgentTodoistCompletionTarget {
        guard TodoistReader.validToken(token), AgentTodoistCompletionTarget.safeID(id) else { throw AgentTodoistCloseIssue.changed }
        let data = try await read(request(path: "tasks/" + id, method: "GET", token: token), max: 256_000)
        // The absence of recurrence/completion fields is not proof of
        // non-recurring or active status. Fail closed on malformed responses.
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object.keys.contains("due"), object.keys.contains("parent_id"), object.keys.contains("completed_at"),
              let row = try? JSONDecoder().decode(TaskRow.self, from: data),
              row.id == id, row.content == title, !row.checked, !row.is_deleted, row.completed_at == nil
        else { throw AgentTodoistCloseIssue.changed }
        guard row.due?.is_recurring != true else { throw AgentTodoistCloseIssue.unsupportedTask }
        let target = AgentTodoistCompletionTarget(id: row.id, title: row.content, revision: row.updated_at,
                                                  projectID: row.project_id, parentID: row.parent_id,
                                                  due: row.due?.date, ownerID: row.user_id)
        guard target.valid else { throw AgentTodoistCloseIssue.changed }
        // A regular close cascades to subtasks. Ask for at most one active
        // child and reject a non-empty or incomplete response.
        let children = try await read(request(path: "tasks", method: "GET", token: token,
            query: [.init(name: "parent_id", value: id), .init(name: "limit", value: "1")]), max: 256_000)
        guard let shape = try? JSONSerialization.jsonObject(with: children) as? [String: Any],
              shape.keys.contains("next_cursor"), let page = try? JSONDecoder().decode(Children.self, from: children)
        else { throw AgentTodoistCloseIssue.unavailable }
        guard page.results.isEmpty, (page.next_cursor ?? "").isEmpty else { throw AgentTodoistCloseIssue.unsupportedTask }
        return target
    }

    fileprivate func close(_ expected: AgentTodoistCompletionTarget, token: String,
                           authorized: @escaping @MainActor () -> Bool) async throws -> String {
        guard authorized(), !Task.isCancelled else { throw AgentTodoistCloseIssue.cancelled }
        let current = try await inspect(id: expected.id, title: expected.title, token: token)
        guard current == expected else { throw AgentTodoistCloseIssue.changed }
        try Task.checkCancellation()
        guard authorized() else { throw AgentTodoistCloseIssue.changed }
        // Todoist v1 does not support conditional writes. The immediately
        // preceding recheck catches known changes, not a simultaneous
        // external edit in the remaining race window.
        let req = request(path: "tasks/" + expected.id + "/close", method: "POST", token: token)
        let reply: Reply
        do { reply = try await http.fetch(req) }
        catch { throw AgentTodoistCloseIssue.uncertain }
        switch reply.status {
        case 204 where reply.body.isEmpty: return expected.id
        case 400, 401, 403, 404, 422, 429: throw AgentTodoistCloseIssue.rejected
        default: throw AgentTodoistCloseIssue.uncertain
        }
    }
}

@MainActor enum AgentTodoistCloseGateway {
    static func perform(_ review: AgentServiceWritePreview,
                        token: String,
                        lock: any AgentServiceWriteLock, writer: AgentTodoistCloser,
                        authorized: @escaping @MainActor () -> Bool) async -> AgentServiceWriteReceipt {
        func answer(_ status: AgentServiceWriteStatus, _ message: String, reference: String? = nil,
                    retained: Bool = false) -> AgentServiceWriteReceipt {
            .init(preview: review, status: status, message: message, reference: reference, lockRetained: retained)
        }
        guard case .todoistComplete(let task) = review.payload, task.valid, authorized(), !Task.isCancelled else {
            return answer(.notSent, AgentServiceWriteIssue.changed.errorDescription!)
        }
        let ticket: UUID
        do { ticket = try lock.begin(.todoistComplete) }
        catch {
            let pending = (error as? AgentServiceWriteIssue) == .pending
            return answer(.notSent, pending ? AgentServiceWriteIssue.pending.errorDescription! :
                          "Хранилище недоступно. Запрос не отправлен.", retained: pending)
        }
        func release() -> Bool {
            do { try lock.finish(.todoistComplete, id: ticket); return true }
            catch { return false }
        }
        do {
            let id = try await writer.close(task, token: token, authorized: authorized)
            let released = release()
            return answer(.confirmed, "Todoist подтвердил завершение выбранной задачи." +
                          (released ? "" : " Локальная блокировка осталась; сначала проверь Todoist."),
                          reference: id, retained: !released)
        } catch {
            let issue = error as? AgentTodoistCloseIssue
            if issue == .uncertain {
                return answer(.uncertain, "Результат завершения неизвестен. Возможно, задача уже завершена. Проверь историю Todoist вручную. Повтора не было.", retained: true)
            }
            // All remaining errors occur during preflight or a definite
            // rejected status. No unknown transport errors escape POST.
            let released = release()
            let status: AgentServiceWriteStatus = issue == .rejected ? .rejected : .notSent
            let message: String
            switch issue {
            case .rejected: message = "Todoist отклонил завершение задачи."
            case .unsupportedTask: message = AgentServiceWriteIssue.unsupportedTask.errorDescription!
            case .changed: message = AgentServiceWriteIssue.changed.errorDescription!
            case .cancelled: message = "Завершение отменено до отправки."
            default: message = error is CancellationError ? "Завершение отменено до отправки." : "Не удалось подтвердить актуальное состояние задачи. Запрос завершения не отправлен."
            }
            return answer(status, message + (released ? "" : " Локальная блокировка осталась."), retained: !released)
        }
    }
}
