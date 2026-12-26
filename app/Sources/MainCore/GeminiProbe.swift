import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sandbox client for a separately authorized Gemini Developer API key.
/// Deliberately not AIProvider: no Dialogue, Workspace, memory, or action
/// access. The only possible request payload is a fixed synthetic example.
@MainActor package final class GeminiProbe {
    package enum Model: String, CaseIterable, Identifiable, Sendable {
        case lite = "gemini-3.5-flash-lite", flash = "gemini-3.8-flash"
        package var id: String { rawValue }
        package var title: String {
            switch self { case .lite: "Gemini 3.5 Flash-Lite"; case .flash: "Gemini 3.8 Flash" }
        }
    }
    package enum Example: String, CaseIterable, Identifiable, Sendable {
        case connection = "Подключение", memory = "Два факта", missing = "Неизвестный факт", plan = "Планирование", dialogue = "Диалог"
        package var id: String { rawValue }
        package var prompt: String {
            switch self {
            case .connection: "Ответь ровно одним словом: OK."
            case .memory: "Вымышленные записи: [0] Моя встреча в студии в четверг в 17:20. [1] Место встречи — зал Сигма. [2] Встреча другого человека в пятницу. Когда и где моя встреча? Укажи только ответ и номера необходимых источников."
            case .missing: "Вымышленные записи: [0] Мой велосипед весит 12 кг. [1] Велосипед соседа стоил 9000 рублей. Сколько стоил мой велосипед? Не догадайся, если цена не записана: ответь НЕИЗВЕСТНО."
            case .plan: "Вымышленный план: доступно 09:00–12:00. Встреча 09:30–10:00, затем обязательный 15-минутный перерыв. Найди самое раннее окно для непрерывной задачи на 45 минут. Ответь коротко, указав начало и конец."
            case .dialogue: "Вымышленная ситуация: я не успел сделать запланированную прогулку, потому что поздно закончил занятия. Предложи один разумный следующий шаг без упрёков и без утверждений о выполненных действиях."
            }
        }
    }
    package struct Result: Equatable, Sendable {
        package let model: Model
        package let text: String
        package let tokens: Int?
    }
    package enum Issue: Error, Equatable, Sendable, LocalizedError {
        case consent, invalidKey, keychain, busy, offline, cancelled, rejected, quota, unavailable, unsupported, incomplete, invalidResponse
        package var message: String {
            switch self {
            case .consent: "Подтвердите бесплатный проект и ознакомьтесь с условиями. Запрос не отправлен."
            case .invalidKey: "Проверьте API-ключ в AI Studio."
            case .keychain: "Не удалось получить доступ к защищённому хранилищу."
            case .busy: "Дождитесь завершения запроса или отмените его."
            case .offline: "Не удалось установить защищённое соединение с Gemini."
            case .cancelled: "Запрос остановлен. Уже переданные токены могут быть учтены провайдером."
            case .rejected: "Gemini отклонила запрос. Проверьте проект, ключ и доступность API для аккаунта."
            case .quota: "Лимит Gemini исчерпан. Запрос не повторяется."
            case .unavailable: "Модель временно недоступна (503). Повторите вручную позже."
            case .unsupported: "Выбранная модель или возможность недоступна."
            case .incomplete: "Ответ не завершён или остановлен провайдером."
            case .invalidResponse: "Некорректный ответ Gemini. Данные не сохранены."
            }
        }
        package var errorDescription: String? { message }
    }
    private struct Response: Decodable {
        struct Candidate: Decodable {
            struct Content: Decodable {
                struct Part: Decodable { let text: String?; let thought: Bool? }
                let parts: [Part]
                let role: String?
            }
            let content: Content?
            let finishReason: String?
        }
        struct Usage: Decodable { let totalTokenCount: Int? }
        let candidates: [Candidate]?
        let modelVersion: String?
        let usageMetadata: Usage?
    }
    private let http: any Transport
    private var busy = false
    package convenience init() { self.init(http: HTTP()) }
    init(http: any Transport) { self.http = http }

    package static func isValidKey(_ key: String) -> Bool {
        (8...512).contains(key.utf8.count) && key.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0)
        }
    }

    package func send(model: Model, example: Example, key: String, confirmedFree: Bool) async throws -> Result {
        guard confirmedFree else { throw Issue.consent }
        guard Self.isValidKey(key) else { throw Issue.invalidKey }
        guard !busy else { throw Issue.busy }
        busy = true
        defer { busy = false }
        do {
            try Task.checkCancellation()
            // Fixed HTTPS origin and allowlist. HTTP uses ephemeral TLS-verified
            // URLSession and refuses redirects. No tools, history, paid routing,
            // API key in URL, retry/fallback, personal context, or debug logging.
            let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/" + model.rawValue + ":generateContent")!
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "contents": [["role": "user", "parts": [["text": example.prompt]]]],
                "generationConfig": ["temperature": 0, "maxOutputTokens": 512]
            ])
            let response = try await http.fetch(request)
            try Task.checkCancellation()
            switch response.status {
            case 200: break
            case 400, 401, 403: throw Issue.rejected
            case 404: throw Issue.unsupported
            case 429: throw Issue.quota
            case 503: throw Issue.unavailable
            default: throw Issue.invalidResponse
            }
            guard response.body.count <= 256_000,
                  let decoded = try? JSONDecoder().decode(Response.self, from: response.body),
                  decoded.modelVersion == model.rawValue, let candidates = decoded.candidates, candidates.count == 1,
                  let candidate = candidates.first else { throw Issue.invalidResponse }
            guard candidate.finishReason == "STOP", let content = candidate.content, content.role == "model" else { throw Issue.incomplete }
            let visible = content.parts.filter { $0.thought != true }
            guard !visible.isEmpty, visible.allSatisfy({ $0.text != nil }) else { throw Issue.invalidResponse }
            let answer = visible.compactMap(\.text).joined()
            guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  answer.utf8.count <= 32_000, !answer.contains(key) else { throw Issue.invalidResponse }
            let tokens = decoded.usageMetadata?.totalTokenCount
            guard tokens.map({ (0...100_000).contains($0) }) ?? true else { throw Issue.invalidResponse }
            return Result(model: model, text: answer, tokens: tokens)
        } catch let error as Issue { throw error }
        catch is CancellationError { throw Issue.cancelled }
        catch let error as URLError { throw error.code == .cancelled ? Issue.cancelled : Issue.offline }
        catch { throw Issue.invalidResponse }
    }
}
