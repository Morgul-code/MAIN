import Foundation

private final class GitHubPublicNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        secure(challenge, respond: completionHandler)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        secure(challenge, respond: completionHandler)
    }
    private func secure(_ challenge: URLAuthenticationChallenge,
                        respond: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host == "api.github.com", !challenge.protectionSpace.isProxy() else {
            respond(.cancelAuthenticationChallenge, nil); return
        }
        respond(.performDefaultHandling, nil)
    }
}

@MainActor package extension GitHubPublicInspector {
    convenience init() {
        self.init(fetch: { request in
            guard GitHubPublicRoute.permits(request) else { throw GitHubInspectorIssue.forbidden }
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
            config.httpShouldSetCookies = false; config.waitsForConnectivity = false
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 25; config.timeoutIntervalForResource = 35
            config.tlsMinimumSupportedProtocolVersion = .TLSv12
            let session = URLSession(configuration: config, delegate: GitHubPublicNoRedirect(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.url == request.url else { throw GitHubInspectorIssue.malformed }
            let remaining = http.value(forHTTPHeaderField: "X-RateLimit-Remaining").flatMap(Int.init)
            let resetAt = http.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(Double.init)
                .flatMap { $0.isFinite && $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
            let nextPage = http.value(forHTTPHeaderField: "Link")?.contains("rel=\"next\"") ?? false
            var body = Data()
            if http.statusCode == 200 {
                guard http.mimeType == "application/json",
                      http.expectedContentLength <= Int64(GitHubPublicRoute.maximumResponseBytes)
                else { throw GitHubInspectorIssue.tooLarge }
                for try await byte in bytes {
                    try Task.checkCancellation()
                    guard body.count < GitHubPublicRoute.maximumResponseBytes else { throw GitHubInspectorIssue.tooLarge }
                    body.append(byte)
                }
            }
            return GitHubPublicReply(status: http.statusCode, body: body, nextPage: nextPage,
                                    remaining: remaining, resetAt: resetAt, retryAfter: retryAfter)
        })
    }
}
