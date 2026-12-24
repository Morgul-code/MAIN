import Foundation
import Network

// A fresh, short-lived, IPv4 loopback listener for each sign-in attempt.
@MainActor final class Loopback {
    private var listener: NWListener?
    private var awaiting: CheckedContinuation<SIWC.Grant, Error>?
    private var timeout: Task<Void, Never>?
    private var peers = [ObjectIdentifier: NWConnection]()
    private var attempt: SIWC.Attempt?

    func signIn(hostID: String, client: String?, consent: Bool, open: @escaping @MainActor (URL) -> Bool)
        async throws -> (SIWC.Attempt, SIWC.Grant) {
        try Task.checkCancellation()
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
                        self.finish(.failure(Failure.callback))
                        return
                    }
                    guard self.attempt == nil else { return }
                    let attempt = SIWC.Attempt(hostID: hostID, client: client, port: port)
                    self.attempt = attempt
                    if !open(attempt.authorization(consent: consent)) { self.finish(.failure(Failure.callback)) }
                case .failed, .cancelled: self.finish(.failure(Failure.callback))
                default: break
                }
            }
        }
        let grant = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                awaiting = continuation
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(180)) } catch { return }
                    self?.finish(.failure(Failure.callback))
                }
                server.start(queue: .main)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) }
        }
        guard let attempt else { throw Failure.callback }
        return (attempt, grant)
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
        var result: Result<SIWC.Grant, Error>?
        if let attempt, start.count == 3, start[0] == "GET", start[1].hasPrefix("/auth/callback?"),
           hosts.count == 1, hosts[0].lowercased() == "host: 127.0.0.1:\(attempt.port)",
           let url = URL(string: "http://127.0.0.1:\(attempt.port)" + String(start[1])) {
            result = Result { try attempt.callback(url) }
        }
        let status = result == nil ? "404 Not Found" : "200 OK"
        let text = "MAIN · Вернитесь в приложение для проверки результата. Эту вкладку можно закрыть."
        let reply = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\nContent-Length: \(text.utf8.count)\r\n\r\n\(text)"
        connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
        if let result { finish(result) }
    }

    private func finish(_ result: Result<SIWC.Grant, Error>) {
        timeout?.cancel()
        listener?.cancel()
        listener = nil
        for connection in peers.values { connection.cancel() }
        peers.removeAll()
        awaiting?.resume(with: result)
        awaiting = nil
    }
}
