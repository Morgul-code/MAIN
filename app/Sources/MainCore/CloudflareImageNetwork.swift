import Foundation
import Security
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

private final class CloudflareImageDelegate: NSObject, URLSessionTaskDelegate {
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

package enum CloudflareImagePNG {
    /// Decode exactly one 1024-square raster and re-encode as PNG without
    /// source properties/EXIF, animation, or compressed attacker metadata.
    @MainActor package static func sanitize(_ data: Data) throws -> Data {
        let side = CloudflareImagePreview.side
        guard (1...CloudflareImagePreview.maxImage).contains(data.count),
              let raster = CloudflareImagePreview.raster(data),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source),
              (raster == .png && type as String == UTType.png.identifier ||
               raster == .jpeg && type as String == UTType.jpeg.identifier ||
               raster == .webp && type as String == UTType.webP.identifier),
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == side,
              (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue == side,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.width == side, image.height == side,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw CloudflareImagePreview.Issue.invalidImage }
        let clean = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(clean, UTType.png.identifier as CFString, 1, nil) else { throw CloudflareImagePreview.Issue.invalidImage }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), (1...CloudflareImagePreview.maxImage).contains(clean.length) else { throw CloudflareImagePreview.Issue.invalidImage }
        return clean as Data
    }
}

@MainActor package extension CloudflareImageGenerator {
    convenience init() {
        self.init(fetch: { request in
            guard let url = request.url, url.scheme == "https", url.host == "api.cloudflare.com",
                  url.port == nil, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                  request.httpMethod == "POST", let data = request.httpBody, data.count <= 4096,
                  let type = request.value(forHTTPHeaderField: "Content-Type"), type.hasPrefix("multipart/form-data; boundary=MAINCloudImage-"),
                  request.value(forHTTPHeaderField: "cf-aig-gateway-id") == nil else { throw CloudflareImagePreview.Issue.invalidInput }
            let components = url.path.split(separator: "/")
            guard components.count == 9, CloudflareImagePreview.endpoint(account: String(components[3])) == url else { throw CloudflareImagePreview.Issue.invalidInput }
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
            config.httpShouldSetCookies = false; config.waitsForConnectivity = false
            config.timeoutIntervalForRequest = 75; config.timeoutIntervalForResource = 120
            config.tlsMinimumSupportedProtocolVersion = .TLSv12
            let session = URLSession(configuration: config, delegate: CloudflareImageDelegate(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.url == url else { throw CloudflareImagePreview.Issue.malformed }
            if http.statusCode != 200 { return (http.statusCode, Data()) }
            guard http.mimeType == "application/json", http.expectedContentLength <= Int64(CloudflareImagePreview.maxResponse) else { throw CloudflareImagePreview.Issue.malformed }
            var body = Data()
            // Append bounded chunks (avoid a per-byte Data mutation where possible).
            var chunk = [UInt8](); chunk.reserveCapacity(32_768)
            for try await byte in bytes {
                guard body.count + chunk.count < CloudflareImagePreview.maxResponse else { throw CloudflareImagePreview.Issue.malformed }
                chunk.append(byte)
                if chunk.count == 32_768 { try Task.checkCancellation(); body.append(contentsOf: chunk); chunk.removeAll(keepingCapacity: true) }
            }
            try Task.checkCancellation(); body.append(contentsOf: chunk)
            return (http.statusCode, body)
        }, sanitize: CloudflareImagePNG.sanitize)
    }
}
