import Foundation
import Security

private final class CloudflareDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        authenticate(challenge, respond: completionHandler)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        authenticate(challenge, respond: completionHandler)
    }
    private func authenticate(_ challenge: URLAuthenticationChallenge,
                              respond: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host == "api.cloudflare.com", !challenge.protectionSpace.isProxy() else {
            respond(.cancelAuthenticationChallenge, nil); return
        }
        respond(.performDefaultHandling, nil)
    }
}

@MainActor package extension CloudflareDialogue {
    convenience init() {
        self.init(fetch: { request in
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.httpShouldSetCookies = false
            config.waitsForConnectivity = false
            config.timeoutIntervalForRequest = 45
            config.timeoutIntervalForResource = 90
            config.tlsMinimumSupportedProtocolVersion = .TLSv12
            let session = URLSession(configuration: config, delegate: CloudflareDelegate(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.url == request.url else { throw CloudflarePreview.Issue.malformed }
            if http.statusCode != 200 { return (http.statusCode, Data()) }
            guard http.mimeType == "application/json",
                  http.expectedContentLength <= Int64(CloudflarePreview.maximumResponseBytes) else { throw CloudflarePreview.Issue.malformed }
            var body = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard body.count < CloudflarePreview.maximumResponseBytes else { throw CloudflarePreview.Issue.malformed }
                body.append(byte)
            }
            return (http.statusCode, body)
        })
    }
}

@MainActor package struct CloudflareKeychain {
    private let service: String
    package init(namespace: ProfileNamespace) { service = "local.main.daily.cloudflare.preview.v1." + namespace.scope }
    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
         kSecAttrAccount: "workers-ai-credential", kSecAttrSynchronizable: false]
    }
    package func load() throws -> CloudflarePreview.Credential? {
        var request = query; request[kSecReturnData] = true; request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data, data.count < 4096,
              let value = try? JSONDecoder().decode(CloudflarePreview.Credential.self, from: data) else { throw CloudflarePreview.Issue.keychain }
        return value
    }
    package func save(_ credential: CloudflarePreview.Credential) throws {
        let data = try JSONEncoder().encode(credential)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query; insert[kSecValueData] = data; insert[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(insert as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw CloudflarePreview.Issue.keychain }
    }
    package func erase() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CloudflarePreview.Issue.keychain }
    }
}
