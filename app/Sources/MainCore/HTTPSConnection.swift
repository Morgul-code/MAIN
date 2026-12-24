import Foundation
import Security
import MainDomain

private final class LabTrust: NSObject, URLSessionTaskDelegate {
    let certificate: Data
    init(_ certificate: Data) { self.certificate = certificate }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, space.host == "127.0.0.1",
              let trust = space.serverTrust, let anchor = SecCertificateCreateWithData(nil, certificate as CFData),
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first, SecCertificateCopyData(leaf) as Data == certificate,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              SecTrustSetAnchorCertificates(trust, [anchor] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil)
        else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

package actor HTTPSConnection: ServerConnection {
    package nonisolated let networked = true
    private let identity: DeviceIdentity
    private let endpoint: URL
    private let certificate: Data
    private var policy = Grants()
    private var epoch: UUID?
    private var session: URLSession?

    package init(device: DeviceIdentity, port: Int, pin: Data) throws {
        guard (1024...65535).contains(port), !pin.isEmpty,
              let url = URL(string: "https://127.0.0.1:\(port)/v1/device") else { throw DomainError.invalid }
        self.identity = device
        self.endpoint = url
        self.certificate = pin
    }

    package func configure(_ next: Grants) { policy = next }
    package func expect(epoch: UUID?) async { self.epoch = epoch }

    private func transport() -> URLSession {
        if let session { return session }
        let config = URLSessionConfiguration.ephemeral
        config.tlsMinimumSupportedProtocolVersion = .TLSv13
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        let fresh = URLSession(configuration: config, delegate: LabTrust(certificate), delegateQueue: nil)
        session = fresh
        return fresh
    }

    package func call(_ route: Request.Route) async throws -> Response {
        let operation: RemoteOperation
        switch route {
        case .changes(let since): operation = .changes(since: since)
        case .commit(let approved):
            try identity.keys.service.verify(approved)
            operation = .commit(approved.approval)
        case .receipt(let id, let digest): operation = .receipt(id, digest: digest)
        case .backup: operation = .backup
        case .previewBackup: operation = .previewBackup
        case .restore: throw DomainError.forbidden
        }
        let signed = try identity.sign(operation, epoch: epoch, restrictions: policy)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.httpBody = try Codec.encode(signed)
        do {
            let (body, response) = try await transport().data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url == endpoint, http.mimeType == "application/json",
                  body.count <= 16 * 1024 * 1024 else { throw DomainError.unavailable }
            return try Codec.decode(Response.self, body)
        } catch let reason as DomainError { throw reason }
        catch { throw DomainError.unavailable }
    }

    package func disconnect() {
        session?.invalidateAndCancel()
        session = nil
    }
}

extension Workspace {
    package static func lab(at root: URL, name: String) throws -> Workspace {
        guard name == "A" || name == "B" else { throw DomainError.invalid }
        let path = root.appendingPathComponent("devices/" + name)
        let device = try LabFiles.read(DeviceIdentity.self, at: path.appendingPathComponent("device.secret"))
        let port = try LabFiles.read(Int.self, at: root.appendingPathComponent("port"))
        let pin = try Data(contentsOf: path.appendingPathComponent("server.der"))
        let connection = try HTTPSConnection(device: device, port: port, pin: pin)
        return try Workspace(directory: path, keys: device.keys, server: connection)
    }
}
