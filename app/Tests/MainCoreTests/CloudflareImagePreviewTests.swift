import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@Suite @MainActor struct CloudflareImagePreviewTests {
    private let pngPrefix = Data([137,80,78,71,13,10,26,10])
    private let jpegPrefix = Data([255,216,255])
    private func credential() throws -> CloudflarePreview.Credential { try .init(account: String(repeating: "a", count: 32), token: String(repeating: "T", count: 40)) }
    private func body(_ image: Data, success: Bool = true) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["success": success, "result": ["image": image.base64EncodedString()]])
    }
    @Test func fixedMultipartOnlyTextAndDimensions() throws {
        let c = try credential()
        let req = try CloudflareImagePreview.request(prompt: "Geometric artwork", credential: c, confirmedFree: true)
        #expect(req.url?.absoluteString == "https://api.cloudflare.com/client/v4/accounts/\(c.account)/ai/run/@cf/black-forest-labs/flux-2-klein-4b")
        #expect(req.httpMethod == "POST")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer " + c.token)
        #expect(req.value(forHTTPHeaderField: "cf-aig-gateway-id") == nil)
        let type = try #require(req.value(forHTTPHeaderField: "Content-Type"))
        let boundary = String(type.dropFirst("multipart/form-data; boundary=".count))
        #expect(boundary.hasPrefix("MAINCloudImage-"))
        let data = try #require(req.httpBody)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text == "--\(boundary)\r\nContent-Disposition: form-data; name=\"prompt\"\r\n\r\nGeometric artwork\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"width\"\r\n\r\n1024\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"height\"\r\n\r\n1024\r\n--\(boundary)--\r\n")
    }
    @Test func rejectsUnconfirmedAndSensitiveInputs() throws {
        let c = try credential()
        #expect(throws: CloudflareImagePreview.Issue.consent) { try CloudflareImagePreview.request(prompt: "Test", credential: c, confirmedFree: false) }
        for prompt in ["", String(repeating: "x", count: 2049), c.account, c.token, "Text\0control"] {
            #expect(throws: CloudflareImagePreview.Issue.invalidInput) { try CloudflareImagePreview.request(prompt: prompt, credential: c, confirmedFree: true) }
        }
        #expect(CloudflareImagePreview.endpoint(account: "../foo") == nil)
    }
    @Test func boundedEnvelopeAndNoURLs() throws {
        #expect(try CloudflareImagePreview.image(status: 200, body: body(jpegPrefix)) == jpegPrefix)
        #expect(try CloudflareImagePreview.image(status: 200, body: body(pngPrefix)) == pngPrefix)
        #expect(throws: CloudflareImagePreview.Issue.limit) { try CloudflareImagePreview.image(status: 429, body: Data()) }
        #expect(throws: CloudflareImagePreview.Issue.denied) { try CloudflareImagePreview.image(status: 403, body: Data()) }
        let failed = try body(pngPrefix, success: false)
        #expect(throws: CloudflareImagePreview.Issue.invalidImage) { try CloudflareImagePreview.image(status: 200, body: failed) }
        let url = Data("{\"result\":{\"image\":\"https://example.test/a.png\"},\"success\":true}".utf8)
        #expect(throws: CloudflareImagePreview.Issue.invalidImage) { try CloudflareImagePreview.image(status: 200, body: url) }
        #expect(throws: CloudflareImagePreview.Issue.malformed) { try CloudflareImagePreview.image(status: 200, body: Data(repeating: 0, count: CloudflareImagePreview.maxResponse + 1)) }
        let tooBig = try body(pngPrefix + Data(repeating: 0, count: CloudflareImagePreview.maxImage))
        #expect(throws: CloudflareImagePreview.Issue.invalidImage) { try CloudflareImagePreview.image(status: 200, body: tooBig) }
    }
    @Test func oneAuthorizationOneRequestAndSanitize() async throws {
        let c = try credential()
        let reply = try body(jpegPrefix)
        var calls = 0, validations = 0
        let flow = CloudflareImageGenerator(fetch: { _ in calls += 1; return (200, reply) }, sanitize: { raw in
            validations += 1; #expect(raw == jpegPrefix); return pngPrefix
        })
        await #expect(throws: CloudflareImagePreview.Issue.consent) { try await flow.generate(prompt: "Art", credential: c) }
        flow.authorize(prompt: "Art", credential: c, confirmedFree: true)
        await #expect(throws: CloudflareImagePreview.Issue.consent) { try await flow.generate(prompt: "Edited art", credential: c) }
        #expect(calls == 0)
        #expect(try await flow.generate(prompt: "Art", credential: c) == pngPrefix)
        await #expect(throws: CloudflareImagePreview.Issue.consent) { try await flow.generate(prompt: "Art", credential: c) }
        #expect(calls == 1 && validations == 1)
    }
    @Test func limitsCancellationAndInvalidRasterNoRetry() async throws {
        let c = try credential(); let good = try body(pngPrefix)
        var calls = 0
        let fail = CloudflareImageGenerator(fetch: { _ in calls += 1; return (429, Data()) }, sanitize: { _ in Issue.record("Unexpected decode"); return Data() })
        fail.authorize(prompt: "Art", credential: c, confirmedFree: true)
        await #expect(throws: CloudflareImagePreview.Issue.limit) { try await fail.generate(prompt: "Art", credential: c) }
        await #expect(throws: CloudflareImagePreview.Issue.consent) { try await fail.generate(prompt: "Art", credential: c) }
        #expect(calls == 1)
        let corrupt = CloudflareImageGenerator(fetch: { _ in (200, good) }, sanitize: { _ in throw CloudflareImagePreview.Issue.invalidImage })
        corrupt.authorize(prompt: "Art", credential: c, confirmedFree: true)
        await #expect(throws: CloudflareImagePreview.Issue.invalidImage) { try await corrupt.generate(prompt: "Art", credential: c) }
        let cancelled = CloudflareImageGenerator(fetch: { _ in throw CancellationError() }, sanitize: { _ in Issue.record("Unexpected decode"); return Data() })
        cancelled.authorize(prompt: "Art", credential: c, confirmedFree: true)
        await #expect(throws: CloudflareImagePreview.Issue.cancelled) { try await cancelled.generate(prompt: "Art", credential: c) }
    }
}
