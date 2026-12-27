import Foundation

struct Reply {
    let status: Int
    let body: Data

    var code: String? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        return (json["error"] as? [String: Any])?["code"] as? String ?? json["error"] as? String
    }

    func checked() throws -> Data {
        guard status == 200 else { throw Failure.remote(status, code) }
        return body
    }
}

extension Failure {
    static func remote(_ status: Int, _ code: String?) -> Failure {
        switch code {
        case "subscription_sharing_usage_limit_exceeded": return .quota
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable": return .provider
        case "subscription_sharing_unsupported_capability", "subscription_sharing_route_not_supported": return .unsupported
        case "subscription_sharing_user_not_eligible": return .restricted
        case "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context": return .scope
        case "subscription_sharing_invalid_user": return .expired
        default: break
        }
        switch status {
        case 401: return .expired
        case 402: return .budget
        case 403: return .restricted
        case 429: return .quota
        default: return .provider
        }
    }
}

/// Bounded OpenRouter 429 metadata. Do not retain response text, provider
/// names, identifiers, cookies, headers or remediation URLs.
struct OpenRouterRateLimit: Error, Equatable, Sendable {
    enum Origin: Equatable, Sendable { case upstream, capacity, newAccount, unknown }
    let origin: Origin
    let retryAfterSeconds: Int?

    private struct Envelope: Decodable {
        struct RemoteError: Decodable {
            struct Metadata: Decodable {
                let limit_source: String?
                let retry_after_seconds: Int?
            }
            let code: Int?
            let metadata: Metadata?
        }
        let error: RemoteError?
    }

    static func parse(_ body: Data, http429: Bool, originHeader: String? = nil,
                      retryHeader: String? = nil) -> Self? {
        guard body.count <= 65_536 else { return http429 ? .init(origin: .unknown, retryAfterSeconds: nil) : nil }
        let error = (try? JSONDecoder().decode(Envelope.self, from: body))?.error
        guard http429 || error?.code == 429 else { return nil }
        let source = error?.metadata?.limit_source
        let origin: Origin = switch source {
        case "upstream_provider_shared_pool": .upstream
        case "openrouter_guardrail_rate_limit": .capacity
        case "openrouter_new_account": .newAccount
        default: originHeader == "provider" ? .upstream : .unknown
        }
        let headerSeconds = retryHeader.flatMap { value -> Int? in
            guard (1...5).contains(value.utf8.count), value.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int(value)
        }
        let delay = headerSeconds ?? error?.metadata?.retry_after_seconds
        return .init(origin: origin, retryAfterSeconds: delay.flatMap { (1...86_400).contains($0) ? $0 : nil })
    }

    var explanation: String {
        let reason: String = switch origin {
        case .upstream: "Бесплатный пул поставщика перегружен или временно ограничен. Это не подтверждает исчерпание дневной квоты OpenRouter."
        case .capacity: "Сработало ограничение пропускной способности аккаунта или рабочего пространства."
        case .newAccount: "OpenRouter сообщил временное ограничение нового аккаунта."
        case .unknown: "Источник ограничения не подтверждён: возможны квота аккаунта или временный лимит модели/провайдера."
        }
        return "OpenRouter: запрос ограничен (429). " + reason + (retryAfterSeconds.map { " Сервис указал подождать как минимум \($0) с." } ?? "") + " Обновите квоту в настройках; если запросы остались, выберите другую бесплатную модель. Автоматического повтора MAIN нет."
    }
}

@MainActor protocol Transport {
    func fetch(_ request: URLRequest) async throws -> Reply
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws
}

/// Bound memory BEFORE accepting an untrusted response byte. A provider
/// cannot force the HTTP client to allocate an unbounded line or body.
struct BoundedResponseBytes {
    let limit: Int
    private(set) var data = Data()
    mutating func append(_ byte: UInt8) throws {
        guard limit > 0, data.count < limit - 1 else { throw Failure.provider }
        data.append(byte)
    }
}
struct BoundedResponseLine {
    let limit: Int
    private var bytes = Data()
    mutating func append(_ byte: UInt8) throws -> String? {
        if byte == 10 { return try takeLine() }
        guard limit > 0, bytes.count < limit - 1 else { throw Failure.interrupted }
        bytes.append(byte)
        return nil
    }
    mutating func finish() throws -> String? {
        guard !bytes.isEmpty else { return nil }
        return try takeLine()
    }
    private mutating func takeLine() throws -> String {
        if bytes.last == 13 { bytes.removeLast() }
        guard let line = String(data: bytes, encoding: .utf8) else { throw Failure.interrupted }
        bytes.removeAll(keepingCapacity: true)
        return line
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor final class HTTP: Transport {
    private let session: URLSession
    private(set) var cancelledStreams = 0
    init(local: Bool = false) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 150
        if local {
            config.connectionProxyDictionary = [
                "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
                "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0,
                "ExceptionsList": ["127.0.0.1"]
            ]
        }
        session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    func fetch(_ request: URLRequest) async throws -> Reply {
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        let limit = 8_000_000
        guard let http = response as? HTTPURLResponse, http.expectedContentLength < Int64(limit) else { throw Failure.provider }
        return try await withTaskCancellationHandler {
            var body = BoundedResponseBytes(limit: limit)
            for try await byte in bytes {
                if body.data.count.isMultiple(of: 4096) { try Task.checkCancellation() }
                try body.append(byte)
            }
            try Task.checkCancellation()
            return Reply(status: http.statusCode, body: body.data)
        } onCancel: { [task = bytes.task] in task.cancel() }
    }

    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        defer {
            bytes.task.cancel()
            if Task.isCancelled { cancelledStreams += 1 }
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.provider }
        if http.statusCode != 200 {
            var data = Data()
            for try await byte in bytes.prefix(65_536) { data.append(byte) }
            if http.statusCode == 429, request.url?.scheme == "https", request.url?.host == "openrouter.ai",
               request.url?.path == "/api/v1/chat/completions",
               let rate = OpenRouterRateLimit.parse(data, http429: true,
                   originHeader: http.value(forHTTPHeaderField: "x-openrouter-error-origin"),
                   retryHeader: http.value(forHTTPHeaderField: "Retry-After")) { throw rate }
            throw Failure.remote(http.statusCode, Reply(status: http.statusCode, body: data).code)
        }
        try await withTaskCancellationHandler {
            var line = BoundedResponseLine(limit: 2_000_000)
            var seen = 0
            for try await byte in bytes {
                if seen.isMultiple(of: 4096) { try Task.checkCancellation() }
                seen = (seen + 1) % 4096
                if let complete = try line.append(byte), try read(complete) { return }
            }
            try Task.checkCancellation()
            if let final = try line.finish(), try read(final) { return }
            throw Failure.interrupted
        } onCancel: { [task = bytes.task] in
            task.cancel()
        }
    }
}
