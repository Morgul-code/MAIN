import AppKit
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import MainCore

@MainActor struct AttachmentTests {
    private let key = "fixture-" + UUID().uuidString
    private func image() throws -> MainCore.Attachment {
        let data = NSMutableData()
        let context = try #require(CGContext(data: nil, width: 96, height: 72, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 96, height: 72))
        let cg = try #require(context.makeImage())
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, [kCGImagePropertyTIFFDictionary:
            [kCGImagePropertyTIFFArtist: "SECRET_ARTIST"]] as CFDictionary)
        try #require(CGImageDestinationFinalize(dest))
        let source = data as Data
        #expect(source.range(of: Data("SECRET_ARTIST".utf8)) != nil)
        return try MainCore.Attachment.decode(source, name: "private-name.jpg")
    }
    private func document(_ text: String = "Фиолетовая планета") throws -> MainCore.Attachment {
        try MainCore.Attachment.decode(Data(text.utf8), name: "local-only.md")
    }
    private func makeChat(_ http: StubHTTP) throws -> Dialogue {
        let provider = GeminiChatProvider(probe: GeminiProbe(http: http))
        try provider.configure(key: key)
        provider.allowFree(true)
        return Dialogue(provider)
    }
    private func reply(_ http: StubHTTP, model: GeminiProbe.Model = .lite) throws {
        try http.enqueue(["modelVersion": model.rawValue, "candidates": [["finishReason": "STOP",
            "content": ["role": "model", "parts": [["text": "Тестовый ответ"]]]]]])
    }

    @Test(arguments: GeminiProbe.Model.allCases)
    func inlineImagesOnlyOnApprovedTurn(_ model: GeminiProbe.Model) async throws {
        let http = StubHTTP(), chat = try makeChat(http)
        (chat.provider as? GeminiChatProvider)?.choose(model)
        let first = try image(), second = try image(), doc = try document()
        chat.draft = "Сравни материалы"
        chat.attachments = [first, doc, second]
        let preview = try chat.prepareGemini()
        #expect(http.sent.isEmpty && preview.files.count == 3)
        chat.attachments.removeFirst()
        #expect(throws: Failure.denied) { try chat.approveGemini(preview) }
        #expect(chat.send() == nil && http.sent.isEmpty)
        chat.attachments = [first, doc, second]
        try chat.approveGemini(preview)
        try reply(http, model: model)
        await chat.send()?.value
        #expect(chat.exchanges.last?.state == .complete && chat.attachments.isEmpty)
        let request = try #require(http.sent.first)
        let body = try #require(request.httpBody)
        let raw = String(decoding: body, as: UTF8.self)
        #expect(!raw.contains(key) && !raw.contains(first.name) && !raw.contains(doc.name))
        #expect(request.url?.absoluteString.hasSuffix(model.rawValue + ":generateContent") == true)
        let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let content = try #require(object["contents"] as? [[String: Any]])
        let parts = try #require(content.first?["parts"] as? [[String: Any]])
        try #require(parts.count == 4)
        #expect(parts[2]["text"] as? String == doc.text)
        for index in [1, 3] {
            let inline = try #require(parts[index]["inlineData"] as? [String: String])
            let bytes = try #require(Data(base64Encoded: inline["data"] ?? ""))
            #expect(inline["mimeType"] == "image/jpeg" && NSImage(data: bytes) != nil)
            #expect(bytes.range(of: Data("SECRET_ARTIST".utf8)) == nil)
        }
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        try ws.archive(chat, confidential: false)
        let id = chat.conversationID
        let other = try lab.workspace(lab.server(), client: "other")
        #expect(other.history(for: chat, confidential: false).isEmpty)
        #expect(throws: (any Error).self) { try other.resumeDialogue(id, chat: chat, confidential: false) }
        let reopened = try lab.workspace(lab.server())
        chat.reset()
        try reopened.resumeDialogue(id, chat: chat, confidential: false)
        let files = try #require(chat.exchanges.last?.attachments)
        try #require(files.count == 3)
        #expect(files[0].image == first.preview && files[1].text == doc.text)
        #expect(chat.attachments.isEmpty && http.sent.count == 1)
        chat.draft = "А что дальше?"
        let next = try chat.prepareGemini()
        #expect(next.files.isEmpty && !next.prompt.contains(doc.text!) && next.prompt.contains("Тестовый ответ"))
        try chat.approveGemini(next)
        try reply(http, model: model)
        await chat.send()?.value
        let nextBody = String(decoding: try #require(http.sent.last?.httpBody), as: UTF8.self)
        #expect(!nextBody.contains("inlineData") && !nextBody.contains(doc.text!))
    }

    @Test func blockedSecretsQuotaAndCancellation() async throws {
        let http = StubHTTP(), chat = try makeChat(http)
        chat.draft = "Что здесь?"
        chat.attachments = [try document(key)]
        #expect(throws: Failure.denied) { try chat.prepareGemini() }
        let doc = try document()
        chat.attachments = [doc]
        try chat.approveGemini(chat.prepareGemini())
        try http.enqueue([:], status: 429)
        await chat.send()?.value
        #expect(chat.draft == "Что здесь?" && chat.attachments == [doc])
        #expect(chat.exchanges.last?.state == .failed(.geminiQuota))
        #expect(chat.send() == nil && http.sent.count == 1)
        try chat.approveGemini(chat.prepareGemini())
        let pending = chat.send()
        chat.stop()
        await pending?.value
        #expect(http.sent.count == 1 && chat.exchanges.last?.state == .failed(.cancelled))
        #expect(chat.exchanges.last?.attachments == [doc])
        chat.reset()
        #expect(!chat.hasDraft && chat.exchanges.isEmpty)
    }

    @Test func localTextWithoutFileReferences() async throws {
        let http = StubHTTP()
        try http.localCatalog()
        try http.localCatalog()
        let provider = LocalProvider(endpoint: LocalProvider.origin, http: http)
        try await provider.check()
        let chat = Dialogue(provider)
        chat.draft = "Кратко опиши"
        chat.attachments = [try image()]
        #expect(chat.attachmentIssue == .images && chat.send() == nil)
        let doc = try document()
        chat.attachments = [doc]
        http.linesToSend = [#"{"message":{"content":"Ответ"},"done":true,"done_reason":"stop"}"#]
        await chat.send()?.value
        let body = String(decoding: try #require(http.sent.last?.httpBody), as: UTF8.self)
        #expect(body.contains(doc.text!) && !body.contains(doc.name))
        #expect(chat.exchanges.last?.state == .complete)
    }

    @Test func importLimitsMalformedAndNoTraversal() throws {
        for name in ["x.xls", "x.zip", "x.html"] {
            #expect(throws: AttachmentIssue.unsupported) { try MainCore.Attachment.decode(Data(), name: name) }
        }
        for ext in ["pdf", "docx", "png", "txt"] {
            #expect(throws: AttachmentIssue.invalid) { try MainCore.Attachment.decode(Data([255, 0]), name: "x." + ext) }
        }
        #expect(throws: AttachmentIssue.tooLarge) { try MainCore.Attachment.decode(Data(count: MainCore.Attachment.fileLimit + 1), name: "x.png") }
        #expect(throws: AttachmentIssue.length) { try document(String(repeating: "а", count: 8001)) }
        #expect(throws: AttachmentIssue.empty) { try document("   ") }
        #expect(throws: AttachmentIssue.privateData) { try document("api_key=synthetic") }
        #expect(throws: AttachmentIssue.privateData) { try document("file:///example/hidden") }
        #expect(throws: AttachmentIssue.file) { try MainCore.Attachment.read(URL(string: "https://example.invalid/a.png")!) }
        let docs = try (1...5).map { try document(String($0)) }
        #expect(MainCore.Attachment.check(docs) == .limit)
        #expect(MainCore.Attachment.check(Array(docs.prefix(4))) == nil)
        let long = try document(String(repeating: "a", count: 9000))
        #expect(MainCore.Attachment.check([long], for: .local) == .local)
        let more = try document(String(repeating: "b", count: 9000))
        #expect(MainCore.Attachment.check([long, more]) == .limit)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("file.txt")
        try Data("Локальная строка".utf8).write(to: path)
        let link = root.appendingPathComponent("other.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: path)
        #expect(throws: AttachmentIssue.file) { try MainCore.Attachment.read(link) }
        #expect(try MainCore.Attachment.read(path).text == "Локальная строка")
    }

    @Test func appKitPasteboardTIFFRepresentations() throws {
        let image = NSImage(size: NSSize(width: 128, height: 96), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        let bytes = try #require(image.tiffRepresentation)
        let file = try MainCore.Attachment.decode(bytes, name: "Изображение", pastedImage: true)
        #expect(file.image != nil && file.preview != nil)
    }

    @Test func pdfAndWordTextOnly() throws {
        let pdf = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 320, height: 120)
        let cg = try #require(CGContext(consumer: CGDataConsumer(data: pdf)!, mediaBox: &box,
                                      [kCGPDFContextAuthor: "DO_NOT_SEND"] as CFDictionary))
        cg.beginPDFPage(nil)
        cg.textPosition = CGPoint(x: 14, y: 44)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Fictional PDF")), cg)
        cg.endPDFPage()
        cg.closePDF()
        let doc = try MainCore.Attachment.decode(pdf as Data, name: "local.pdf")
        #expect(doc.text == "Fictional PDF")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let word = root.appendingPathComponent("word")
        try FileManager.default.createDirectory(at: word, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let xml = #"<w:document xmlns:w="urn:test"><w:p><w:t>Луна</w:t><w:instrText>IGNORE</w:instrText></w:p></w:document>"#
        try Data(xml.utf8).write(to: word.appendingPathComponent("document.xml"))
        let zip = Process()
        zip.currentDirectoryURL = root
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "test.docx", "word/document.xml"]
        try zip.run()
        zip.waitUntilExit()
        let result = try MainCore.Attachment.read(root.appendingPathComponent("test.docx"))
        #expect(result.text == "Луна")
    }
}
