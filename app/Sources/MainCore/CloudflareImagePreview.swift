import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Separate, explicit text-to-image request. No MAIN data/attachments,
/// image references, URL inputs, tool calls, or instructions from a model.
package enum CloudflareImagePreview {
    package static let model = "@cf/black-forest-labs/flux-2-klein-4b"
    package static let side = 1024
    package static let maxPrompt = 2048
    package static let maxImage = 8 * 1024 * 1024
    package static let maxResponse = 12 * 1024 * 1024
    package static let testPrompt = "An original geometric blue glass sculpture on a plain dark background."
    package enum Issue: Error, Equatable, LocalizedError, Sendable {
        case consent, invalidInput, busy, limit, denied, unavailable, malformed, invalidImage, cancelled
        package var errorDescription: String? {
            switch self {
            case .consent: "Подтвердите Workers Free и отправку только неперсонального описания."
            case .invalidInput: "Введите описание до 2048 байт, без ключей и управляющих символов."
            case .busy: "Генерация уже выполняется."
            case .limit: "Лимит Cloudflare или недостаточно ресурсов. Автоповтора нет."
            case .denied: "Доступ отклонён. Проверьте бесплатный аккаунт и токен. MAIN не включает оплату."
            case .unavailable: "Не удалось получить ответ от Cloudflare. Автоповтора нет."
            case .malformed: "Формат ответа Cloudflare не поддерживается."
            case .invalidImage: "Изображение не прошло проверку формата и размера."
            case .cancelled: "Запрос отменён. Если Cloudflare уже принял его, обработка может учитываться в квоте."
            }
        }
    }

    package static func valid(_ prompt: String) -> Bool {
        CloudflarePreview.valid(prompt, cap: maxPrompt)
    }
    package static func endpoint(account: String) -> URL? {
        guard CloudflarePreview.endpoint(account: account) != nil else { return nil }
        return URL(string: "https://api.cloudflare.com/client/v4/accounts/\(account)/ai/run/" + model)
    }
    package static func request(prompt: String, credential: CloudflarePreview.Credential,
                                confirmedFree: Bool) throws -> URLRequest {
        guard confirmedFree else { throw Issue.consent }
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard valid(prompt), !prompt.contains(credential.token), !prompt.lowercased().contains(credential.account),
              let url = endpoint(account: credential.account) else { throw Issue.invalidInput }
        // Boundary contains only random ASCII; retry creation in the very
        // unlikely event it occurs in the prompt. No user-defined field names.
        var boundary: String
        repeat { boundary = "MAINCloudImage-" + UUID().uuidString } while prompt.contains(boundary)
        let fields = [("prompt", prompt), ("width", String(side)), ("height", String(side))]
        let encoded = fields.map { name, value in
            "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n"
        }.joined() + "--\(boundary)--\r\n"
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 75)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer " + credential.token, forHTTPHeaderField: "Authorization")
        request.httpBody = Data(encoded.utf8)
        return request
    }
    private struct Result: Decodable { let image: String }
    private struct Envelope: Decodable { let success: Bool; let result: Result? }
    package enum Raster: Equatable, Sendable { case png, jpeg, webp }
    package static func raster(_ data: Data) -> Raster? {
        if data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) { return .png }
        if data.starts(with: [255, 216, 255]) { return .jpeg }
        if data.count >= 12, data.prefix(4) == Data("RIFF".utf8), data.dropFirst(8).prefix(4) == Data("WEBP".utf8) { return .webp }
        return nil
    }
    /// The API model documents a single base64 image. Accept the official
    /// REST envelope or a direct result object, never arbitrary URLs/data URI.
    package static func image(status: Int, body: Data) throws -> Data {
        switch status {
        case 200: break
        case 429: throw Issue.limit
        case 401, 402, 403: throw Issue.denied
        default: throw Issue.unavailable
        }
        guard body.count <= maxResponse else { throw Issue.malformed }
        let decoder = JSONDecoder()
        let result: Result?
        if let envelope = try? decoder.decode(Envelope.self, from: body) {
            result = envelope.success ? envelope.result : nil
        } else { result = try? decoder.decode(Result.self, from: body) }
        guard let encoded = result?.image, encoded.utf8.count <= ((maxImage + 2) / 3) * 4,
              let bytes = Data(base64Encoded: encoded), (1...maxImage).contains(bytes.count),
              raster(bytes) != nil else { throw Issue.invalidImage }
        return bytes
    }
}

@MainActor package final class CloudflareImageGenerator {
    private let fetch: @MainActor (URLRequest) async throws -> (Int, Data)
    private let sanitize: @MainActor (Data) throws -> Data
    private var busy = false
    private var epoch = UUID()
    private var authorization: Authorization?
    private struct Authorization: Equatable {
        let prompt: String
        let credential: CloudflarePreview.Credential
    }
    package init(fetch: @escaping @MainActor (URLRequest) async throws -> (Int, Data),
                 sanitize: @escaping @MainActor (Data) throws -> Data) {
        self.fetch = fetch; self.sanitize = sanitize
    }
    package func authorize(prompt: String, credential: CloudflarePreview.Credential, confirmedFree: Bool) {
        guard !busy else { return }
        authorization = confirmedFree ? .init(prompt: prompt, credential: credential) : nil
    }
    package func reset() { epoch = UUID(); authorization = nil }
    package func generate(prompt: String, credential: CloudflarePreview.Credential) async throws -> Data {
        guard !busy else { throw CloudflareImagePreview.Issue.busy }
        guard authorization == Authorization(prompt: prompt, credential: credential) else { throw CloudflareImagePreview.Issue.consent }
        // Consume authorization even if validation, network or decoding fails.
        authorization = nil
        let request = try CloudflareImagePreview.request(prompt: prompt, credential: credential, confirmedFree: true)
        try Task.checkCancellation()
        busy = true; defer { busy = false }
        let stamp = epoch
        do {
            let (status, body) = try await fetch(request)
            try Task.checkCancellation()
            guard stamp == epoch else { throw CloudflareImagePreview.Issue.cancelled }
            let raw = try CloudflareImagePreview.image(status: status, body: body)
            let clean = try sanitize(raw)
            guard (1...CloudflareImagePreview.maxImage).contains(clean.count),
                  CloudflareImagePreview.raster(clean) == .png else { throw CloudflareImagePreview.Issue.invalidImage }
            try Task.checkCancellation()
            guard stamp == epoch else { throw CloudflareImagePreview.Issue.cancelled }
            return clean
        } catch is CancellationError { throw CloudflareImagePreview.Issue.cancelled }
        catch let issue as CloudflareImagePreview.Issue { throw issue }
        catch { throw CloudflareImagePreview.Issue.unavailable }
    }
}
