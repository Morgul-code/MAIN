import Foundation
import ImageIO
import UniformTypeIdentifiers
import PDFKit
import Darwin

package enum AttachmentIssue: String, Error {
    case unsupported = "Выберите PNG, JPEG, HEIC, TIFF, WebP, PDF, TXT, Markdown или DOCX."
    case file = "Файл недоступен. Выберите локальный файл без ссылок."
    case tooLarge = "Максимум 12 МБ на файл, 48 Мп на изображение."
    case invalid = "Не удалось прочитать файл. Для текста нужна кодировка UTF-8."
    case empty = "Нет доступного текста. Для сканов прикрепите изображение страницы."
    case locked = "PDF защищён паролем."
    case length = "Сократите документы до 16 000 байт текста и 80 страниц на PDF."
    case privateData = "В тексте обнаружен путь или возможный ключ. Удалите его перед отправкой."
    case limit = "На сообщение доступно 4 вложения, до 6 МБ изображений и 16 000 байт текста."
    case images = "Эта модель не принимает изображения. Выберите Gemini или уберите изображения."
    case demo = "В демо нет анализа файлов. Выберите модель."
    case openrouter = "OpenRouter пока принимает только обычный текст. Для вложений выберите локальную модель или Gemini."
    case local = "Для локальной модели сократите документы и вопрос до 4 000 байт."
    case command = "Вложения доступны для обычного вопроса модели. Для команды уберите вложения."
}

// Only local display names and flattened content survive import. No file references.
package struct Attachment: Identifiable, Equatable, Sendable, Codable {
    package let id: UUID
    package let name: String
    package let image: Data?
    package let text: String?
    package let preview: Data?
    package static let countLimit = 4
    package static let fileLimit = 12_000_000
    private static let textLimit = 16_000

    private init(name: String, image: Data? = nil, text: String? = nil, preview: Data? = nil, id: UUID = UUID()) {
        self.id = id
        self.name = name
        self.image = image
        self.text = text
        self.preview = preview
    }

    var archived: Self {
        guard let preview else { return self }
        return Self(name: name, image: preview, id: id)
    }

    package static func check(_ files: [Self], for mode: Mode? = nil, question: String = "") -> AttachmentIssue? {
        guard !files.isEmpty else { return nil }
        guard files.count <= countLimit, Set(files.map(\.id)).count == files.count,
              files.reduce(0, { $0 + ($1.image?.count ?? 0) }) <= 6_000_000,
              files.reduce(0, { $0 + ($1.text?.utf8.count ?? 0) }) <= textLimit else { return .limit }
        if mode == .demo { return .demo }
        if mode == .openrouter { return .openrouter }
        if let mode, mode != .gemini, files.contains(where: { $0.image != nil }) { return .images }
        if mode == .local && files.reduce(question.utf8.count, { $0 + ($1.text?.utf8.count ?? 0) }) > 4000 {
            return .local
        }
        if suspect(question) { return .privateData }
        return nil
    }

    static func suspect(_ text: String) -> Bool {
        text.range(of: #"(?i)(?:file://|(?:^|[\s"'=])(?:~/|/(?:Users|home|private|var|tmp|Volumes|etc|opt|Library|root|usr|Applications|System|data|mnt|srv)/|[a-z]:\\)|-----BEGIN [\w ]*PRIVATE KEY|(?:api[_-]?key|password|authorization|access_token|refresh_token|secret)\s*["']?\s*[:=]|bearer\s+\S{8,}|(?:AIza|sk-|ghp_|github_pat_)[a-z0-9._-]{12,})"#, options: .regularExpression) != nil
    }

    package static func read(_ url: URL) throws -> Self {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { throw AttachmentIssue.file }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let fd: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        }
        guard fd >= 0 else { throw AttachmentIssue.file }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw AttachmentIssue.file }
        guard info.st_size <= fileLimit else { throw AttachmentIssue.tooLarge }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? handle.read(upToCount: fileLimit + 1) else { throw AttachmentIssue.file }
        return try decode(data, name: url.lastPathComponent)
    }

    package static func decode(_ data: Data, name: String, pastedImage: Bool = false) throws -> Self {
        guard data.count <= fileLimit else { throw AttachmentIssue.tooLarge }
        let component = (name as NSString).lastPathComponent
        let label = suspect(component) ? "Вложение" : String(component.filter { !$0.isNewline }.prefix(120))
        let ext = (name as NSString).pathExtension.lowercased()
        let content: String
        switch pastedImage ? "png" : ext {
        case "png", "jpg", "jpeg", "heic", "tiff", "tif", "webp":
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let type = CGImageSourceGetType(source) as String?,
                  [UTType.png, .jpeg, .heic, .tiff, .webP].contains(where: { $0.identifier == type }),
                  // AppKit places multiple resolution representations in pasteboard TIFFs.
                  CGImageSourceGetCount(source) == 1 || (pastedImage && type == UTType.tiff.identifier),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw AttachmentIssue.invalid }
            guard width > 0, height > 0, width <= 48_000_000 / height else { throw AttachmentIssue.tooLarge }
            let image = try raster(source, pixels: 2048, quality: 0.88)
            let preview = try raster(source, pixels: 480, quality: 0.68)
            return Self(name: label, image: image, preview: preview)
        case "txt", "md", "markdown":
            guard let value = String(data: data, encoding: .utf8), !value.contains("\0") else { throw AttachmentIssue.invalid }
            content = value
        case "pdf":
            guard data.starts(with: "%PDF-".utf8), let pdf = PDFDocument(data: data) else { throw AttachmentIssue.invalid }
            guard !pdf.isLocked, pdf.allowsCopying else { throw AttachmentIssue.locked }
            guard pdf.pageCount <= 80 else { throw AttachmentIssue.length }
            var value = ""
            for i in 0..<pdf.pageCount {
                try Task.checkCancellation()
                value += (pdf.page(at: i)?.string ?? "") + "\n"
                guard value.utf8.count <= textLimit else { throw AttachmentIssue.length }
            }
            content = value
        case "docx": content = try WordText.extract(data)
        default: throw AttachmentIssue.unsupported
        }
        let clean = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw AttachmentIssue.empty }
        guard clean.utf8.count <= textLimit else { throw AttachmentIssue.length }
        guard !suspect(clean) else { throw AttachmentIssue.privateData }
        return Self(name: label, text: clean)
    }

    // Render pixels into a fresh RGB canvas, applying orientation but discarding
    // EXIF, GPS, embedded previews, alpha-hidden pixels and source color profiles.
    private static func raster(_ source: CGImageSource, pixels: Int, quality: Double) throws -> Data {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: pixels]
        let bytes = NSMutableData()
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let canvas = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8,
                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let dest = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw AttachmentIssue.invalid
        }
        let rect = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(rect)
        canvas.draw(cg, in: rect)
        guard let rgb = canvas.makeImage() else { throw AttachmentIssue.invalid }
        CGImageDestinationAddImage(dest, rgb, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw AttachmentIssue.invalid }
        return bytes as Data
    }
}
