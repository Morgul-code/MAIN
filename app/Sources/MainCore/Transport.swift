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
        case 403: return .restricted
        case 429: return .quota
        default: return .provider
        }
    }
}

@MainActor protocol Transport {
    func fetch(_ request: URLRequest) async throws -> Reply
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws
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
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, data.count < 8_000_000 else { throw Failure.provider }
        return Reply(status: http.statusCode, body: data)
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
            throw Failure.remote(http.statusCode, Reply(status: http.statusCode, body: data).code)
        }
        try await withTaskCancellationHandler {
            for try await line in bytes.lines {
                try Task.checkCancellation()
                guard line.utf8.count < 2_000_000 else { throw Failure.interrupted }
                if try read(line) { return }
            }
            throw Failure.interrupted
        } onCancel: { [task = bytes.task] in
            task.cancel()
        }
    }
}
