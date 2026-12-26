import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Deliberately isolated: accepts only explicit dialog text, not Workspace,
/// Conversation, history, attachments, memory, or action tools.
package enum CloudflarePreview {
    package enum Model: String, CaseIterable, Identifiable, Sendable {
        case small = "@cf/openai/gpt-oss-20b"
        case large = "@cf/openai/gpt-oss-120b"
        package var id: String { rawValue }
        package var title: String { self == .small ? "GPT-OSS 20B" : "GPT-OSS 120B" }
    }
    package enum Issue: Error, Equatable, LocalizedError, Sendable {
        case invalidCredential, consent, invalidInput, busy, limit, denied, unavailable, malformed, incomplete, cancelled, keychain
        package var errorDescription: String? {
            switch self {
            case .invalidCredential: "Проверьте Account ID и ограниченный API Token."
            case .consent: "Подтвердите Workers Free без платных методов и отправку только неперсонального текста."
            case .invalidInput: "Допускается непустой текст до 2048 байт и общий контекст до 8192 байт."
            case .busy: "Запрос уже выполняется."
            case .limit: "Лимит или загрузка сервиса. Автоматического повтора нет."
            case .denied: "Доступ отклонён. Проверьте аккаунт и токен. MAIN не включает оплату."
            case .unavailable: "Не удалось подключиться к Cloudflare. Повтора нет."
            case .malformed: "Неподдерживаемый ответ Cloudflare."
            case .incomplete: "Модель остановлена до завершения ответа."
            case .cancelled: "Запрос отменён. Уже принятую сервисом обработку отменить невозможно."
            case .keychain: "Не удалось обратиться к защищённому хранилищу macOS."
            }
        }
    }

    package struct Credential: Codable, Equatable, Sendable {
        package let account: String
        package let token: String
        package init(account: String, token: String) throws {
            guard account.utf8.count == 32, account.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }),
                  (20...256).contains(token.utf8.count),
                  token.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) || (65...90).contains($0) || $0 == 45 || $0 == 95 }) else {
                throw Issue.invalidCredential
            }
            self.account = account.lowercased(); self.token = token
        }
        package init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(account: c.decode(String.self, forKey: .account), token: c.decode(String.self, forKey: .token))
        }
    }
    package struct Turn: Identifiable, Equatable, Sendable {
        package let id = UUID()
        package let question: String
        package let answer: String
    }
    private struct Message: Encodable {
        let role: String
        let content: String
    }
    private struct Payload: Encodable {
        let model: String
        let messages: [Message]
        let max_tokens = 1024
        let stream = false
        let options: Options = .init()
        struct Options: Encodable { let rejectIfBusy = true }
    }
    package struct Result: Equatable, Sendable {
        package let text: String
        package let totalTokens: Int?
    }
    package static let fixedTest = "Answer in English with exactly one word: OK."
    package static let maximumResponseBytes = 256 * 1024
    package static let maxTurns = 6

    package static func endpoint(account: String) -> URL? {
        guard account.utf8.count == 32,
              account.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return URL(string: "https://api.cloudflare.com/client/v4/accounts/\(account)/ai/v1/chat/completions")
    }
    static func valid(_ text: String, cap: Int) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            text.utf8.count <= cap && !AgentMissionModelContract.suspect(text) &&
            text.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) || $0 == "\n" || $0 == "\t" || $0 == "\r" }
    }
    package static func request(credential: Credential, model: Model, question: String, turns: [Turn], confirmedSyntheticFree: Bool) throws -> URLRequest {
        guard confirmedSyntheticFree else { throw Issue.consent }
        guard let url = endpoint(account: credential.account),
              turns.count < maxTurns,
              valid(question, cap: 2048), !question.contains(credential.token), !question.lowercased().contains(credential.account),
              turns.allSatisfy({ valid($0.question, cap: 2048) && valid($0.answer, cap: 8192) && !$0.answer.contains(credential.token) && !$0.answer.lowercased().contains(credential.account) }),
              turns.reduce(question.utf8.count, { $0 + $1.question.utf8.count + $1.answer.utf8.count }) <= 8192
        else { throw Issue.invalidInput }
        let messages = turns.flatMap { [Message(role: "user", content: $0.question), Message(role: "assistant", content: $0.answer)] } + [Message(role: "user", content: question)]
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("Bearer " + credential.token, forHTTPHeaderField: "Authorization")
        r.httpBody = try JSONEncoder().encode(Payload(model: model.rawValue, messages: messages))
        return r
    }

    private struct Response: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let role: String?; let content: String?; let tool_calls: [IgnoredTool]? }
            struct IgnoredTool: Decodable {}
            let message: Message?
            let finish_reason: String?
        }
        struct Usage: Decodable { let total_tokens: Int? }
        let model: String?
        let choices: [Choice]?
        let usage: Usage?
    }
    private struct Envelope: Decodable { let success: Bool; let result: Response? }
    package static func decode(status: Int, body: Data, model: Model) throws -> Result {
        switch status {
        case 200: break
        case 429: throw Issue.limit
        case 401, 403, 402: throw Issue.denied
        default: throw Issue.unavailable
        }
        guard body.count <= maximumResponseBytes else { throw Issue.malformed }
        let decoder = JSONDecoder()
        let response: Response?
        if let envelope = try? decoder.decode(Envelope.self, from: body) {
            response = envelope.success ? envelope.result : nil
        } else {
            response = try? decoder.decode(Response.self, from: body)
        }
        guard let r = response,
              r.model == model.rawValue || r.model == String(model.rawValue.dropFirst("@cf/openai/".count)),
              let choices = r.choices, choices.count == 1, let choice = choices.first,
              choice.message?.role == "assistant", choice.message?.tool_calls?.isEmpty != false else { throw Issue.malformed }
        guard choice.finish_reason == "stop" else { throw Issue.incomplete }
        guard let text = choice.message?.content, valid(text, cap: 8192) else { throw Issue.malformed }
        return Result(text: text, totalTokens: r.usage?.total_tokens.flatMap { (0...128_000).contains($0) ? $0 : nil })
    }
}

/// Single transport request at a time; consent binds to exact credential/model
/// and remains memory-only. Changing settings or closing the window revokes it.
@MainActor package final class CloudflareDialogue {
    package private(set) var turns: [CloudflarePreview.Turn] = []
    package private(set) var attempts = 0
    private var confirmed: CloudflarePreview.Credential?
    private var selected: CloudflarePreview.Model?
    private var busy = false
    private var epoch = UUID()
    private let fetch: @MainActor (URLRequest) async throws -> (Int, Data)
    package init(fetch: @escaping @MainActor (URLRequest) async throws -> (Int, Data)) { self.fetch = fetch }
    package func authorize(_ credential: CloudflarePreview.Credential, model: CloudflarePreview.Model, confirmedSyntheticFree: Bool) {
        guard !busy else { return }
        if credential != confirmed || model != selected || !confirmedSyntheticFree { reset() }
        confirmed = confirmedSyntheticFree ? credential : nil
        selected = confirmedSyntheticFree ? model : nil
    }
    package func reset() { epoch = UUID(); confirmed = nil; selected = nil; turns = []; attempts = 0 }
    package func send(_ question: String, credential: CloudflarePreview.Credential, model: CloudflarePreview.Model) async throws -> CloudflarePreview.Result {
        guard !busy else { throw CloudflarePreview.Issue.busy }
        guard confirmed == credential, selected == model else { throw CloudflarePreview.Issue.consent }
        guard attempts < CloudflarePreview.maxTurns else { throw CloudflarePreview.Issue.limit }
        let request = try CloudflarePreview.request(credential: credential, model: model, question: question, turns: turns, confirmedSyntheticFree: true)
        try Task.checkCancellation()
        busy = true; attempts += 1
        let stamp = epoch
        defer { busy = false }
        do {
            let (status, data) = try await fetch(request)
            try Task.checkCancellation()
            guard stamp == epoch else { throw CloudflarePreview.Issue.cancelled }
            let answer = try CloudflarePreview.decode(status: status, body: data, model: model)
            turns.append(.init(question: question, answer: answer.text))
            return answer
        } catch is CancellationError { throw CloudflarePreview.Issue.cancelled }
        catch let issue as CloudflarePreview.Issue { throw issue }
        catch { throw CloudflarePreview.Issue.unavailable }
    }
}
