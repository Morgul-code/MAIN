import Foundation
import CryptoKit
import Network

private final class DriveNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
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
              ["www.googleapis.com", "oauth2.googleapis.com"].contains(challenge.protectionSpace.host),
              !challenge.protectionSpace.isProxy() else {
            respond(.cancelAuthenticationChallenge, nil); return
        }
        respond(.performDefaultHandling, nil)
    }
}

/// Byte-limited native transport. Refuses redirects, cookies, caches,
/// nonofficial destinations and any write or file-content request to Drive.
@MainActor private final class DriveHTTP: DriveTransport {
    private let session: URLSession
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 35
        session = URLSession(configuration: config, delegate: DriveNoRedirect(), delegateQueue: nil)
    }

    func fetch(_ request: URLRequest, maxBytes: Int) async throws -> DriveReply {
        guard let url = request.url, url.scheme == "https", url.port == nil,
              url.user == nil, url.password == nil, url.fragment == nil,
              (1...1_000_000).contains(maxBytes) else { throw DriveIssue.denied }
        let permitted = ((url == DriveAttempt.token || url == DriveAttempt.revoke) && request.httpMethod == "POST") ||
            (url.host == "www.googleapis.com" && request.httpMethod == "GET" && request.httpBody == nil &&
             (url.path == "/drive/v3/files" || url.path == "/drive/v3/about"))
        guard permitted else { throw DriveIssue.denied }
        if url.host == "www.googleapis.com" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            var fields: [String: String] = [:]
            for item in items {
                guard fields[item.name] == nil, let value = item.value else { throw DriveIssue.denied }
                fields[item.name] = value
            }
            if url.path == "/drive/v3/about" {
                guard fields == ["fields": "user(permissionId,emailAddress)"] else { throw DriveIssue.denied }
            } else {
                let allowed = Set(["q", "fields", "pageSize", "spaces", "corpora", "orderBy", "includeItemsFromAllDrives", "supportsAllDrives", "pageToken"])
                guard Set(fields.keys).isSubset(of: allowed),
                      fields["fields"] == "nextPageToken,incompleteSearch,files(id,name,mimeType,modifiedTime,size)",
                      fields["q"]?.hasPrefix("trashed = false") == true,
                      fields["pageSize"] == String(DriveReader.pageSize),
                      fields["spaces"] == "drive", fields["corpora"] == "user",
                      fields["orderBy"] == "modifiedTime desc",
                      fields["includeItemsFromAllDrives"] == "false", fields["supportsAllDrives"] == "false"
                else { throw DriveIssue.denied }
            }
        }
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let response = response as? HTTPURLResponse, response.url == request.url else { throw DriveIssue.invalid }
        if response.expectedContentLength > Int64(maxBytes) { throw DriveIssue.limit }
        var body = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard body.count < maxBytes else { throw DriveIssue.limit }
            body.append(byte)
        }
        return DriveReply(status: response.statusCode, body: body)
    }
}
package extension DriveReader {
    convenience init() { self.init(http: DriveHTTP()) }

    /// The caller opens the real system browser, not a WebView. Neither the
    /// Google account password nor cookies ever pass through MAIN.
    func connect(config: DriveDesktopConfig, open: @escaping @MainActor (URL) -> Bool) async throws -> DriveCredential {
        reset()
        let (attempt, code) = try await DriveLoopback().signIn(config: config, open: open)
        return try await authorize(attempt, code: code)
    }


}

@MainActor private final class DriveLoopback {
    private var listener: NWListener?
    private var awaiting: CheckedContinuation<String, Error>?
    private var timeout: Task<Void, Never>?
    private var peers = [ObjectIdentifier: NWConnection]()
    private var attempt: DriveAttempt?

    func signIn(config: DriveDesktopConfig, open: @escaping @MainActor (URL) -> Bool)
        async throws -> (DriveAttempt, String) {
        try Task.checkCancellation()
        guard config.isValid else { throw DriveIssue.configuration }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let server = try NWListener(using: parameters)
        listener = server
        server.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.connect(connection) }
        }
        server.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.awaiting != nil else { return }
                switch state {
                case .ready:
                    guard let port = self.listener?.port?.rawValue else {
                        self.finish(.failure(DriveIssue.callback)); return
                    }
                    guard self.attempt == nil else { return }
                    let verifier = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).url64 }
                    let state = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).url64 }
                    let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).url64
                    let attempt = DriveAttempt(config: config, port: port, state: state, verifier: verifier, challenge: challenge)
                    self.attempt = attempt
                    if !open(attempt.authorization()) { self.finish(.failure(DriveIssue.callback)) }
                case .failed, .cancelled: self.finish(.failure(DriveIssue.callback))
                default: break
                }
            }
        }
        let code = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                awaiting = continuation
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(180)) } catch { return }
                    self?.finish(.failure(DriveIssue.callback))
                }
                server.start(queue: .main)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) }
        }
        guard let attempt else { throw DriveIssue.callback }
        return (attempt, code)
    }

    private func connect(_ connection: NWConnection) {
        guard awaiting != nil, peers.count < 8,
              case let .hostPort(host, _) = connection.endpoint, host == .ipv4(.loopback)
        else { connection.cancel(); return }
        peers[ObjectIdentifier(connection)] = connection
        connection.start(queue: .main)
        receive(connection, Data())
    }

    private func receive(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, ended, error in
            Task { @MainActor in
                guard let self, self.awaiting != nil else { connection.cancel(); return }
                let bytes = buffer + (data ?? Data())
                if bytes.count <= 16_384, error == nil {
                    if let split = bytes.range(of: Data("\r\n\r\n".utf8)) {
                        self.respond(connection, String(decoding: bytes[..<split.lowerBound], as: UTF8.self))
                        return
                    }
                    if !ended { self.receive(connection, bytes); return }
                }
                self.peers[ObjectIdentifier(connection)] = nil
                connection.cancel()
            }
        }
    }

    private func respond(_ connection: NWConnection, _ headers: String) {
        peers[ObjectIdentifier(connection)] = nil
        let lines = headers.components(separatedBy: "\r\n")
        let start = lines[0].split(separator: " ")
        let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
        var result: Result<String, Error>?
        if let attempt, start.count == 3, start[0] == "GET", start[1].hasPrefix("/?"),
           hosts.count == 1, hosts[0].lowercased() == "host: 127.0.0.1:\(attempt.port)",
           let url = URL(string: "http://127.0.0.1:\(attempt.port)" + String(start[1])) {
            do { result = .success(try attempt.callback(url)) }
            catch DriveIssue.cancelledSignIn { result = .failure(DriveIssue.cancelledSignIn) }
            catch { /* Unverified callbacks do not terminate the attempt. */ }
        }
        let status = result == nil ? "404 Not Found" : "200 OK"
        let text = result == nil ? "Ожидается подтверждение Google." : "MAIN · Вернитесь в приложение. Эту вкладку можно закрыть."
        let reply = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\nContent-Length: \(text.utf8.count)\r\n\r\n\(text)"
        connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
        if let result { finish(result) }
    }

    private func finish(_ result: Result<String, Error>) {
        timeout?.cancel()
        listener?.cancel()
        listener = nil
        for connection in peers.values { connection.cancel() }
        peers.removeAll()
        awaiting?.resume(with: result)
        awaiting = nil
    }
}
