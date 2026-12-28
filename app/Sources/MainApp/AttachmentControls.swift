import SwiftUI
import UniformTypeIdentifiers
import MainCore

enum AttachmentSource: Sendable {
    case file(URL)
    case image(Data)

    @concurrent func read() async throws -> Attachment {
        try Task.checkCancellation()
        switch self {
        case .file(let url): return try Attachment.read(url)
        case .image(let bytes): return try Attachment.decode(bytes, name: "Изображение", pastedImage: true)
        }
    }
}

@MainActor extension Client {
    func chooseFiles() {
        guard chat.reviewedContextDraft == nil, !locked else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP, .pdf, .plainText]
            + ["md", "markdown", "docx"].compactMap { UTType(filenameExtension: $0) }
        panel.message = "До 4 файлов по 12 МБ. Содержимое можно проверить до отправки."
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        importFiles(count: urls.count) { .file(urls[$0]) }
    }

    // Snapshot the pasteboard only on an explicit Cmd+V in the chat window.
    func pasteFiles(_ pasteboard: NSPasteboard) -> Bool {
        guard let items = pasteboard.pasteboardItems, !items.isEmpty,
              items.contains(where: { $0.types.contains { [.fileURL, .png, .tiff].contains($0) } }) else { return false }
        guard chat.reviewedContextDraft == nil, !locked else { return true }
        guard items.count + chat.attachments.count <= Attachment.countLimit else {
            actionMessage = AttachmentIssue.limit.rawValue
            return true
        }
        let sources = items.compactMap { item -> AttachmentSource? in
            if let raw = item.string(forType: .fileURL), let url = URL(string: raw) { return .file(url) }
            if let data = item.data(forType: .png) ?? item.data(forType: .tiff) { return .image(data) }
            return nil
        }
        guard sources.count == items.count else {
            actionMessage = AttachmentIssue.unsupported.rawValue
            return true
        }
        importFiles(count: sources.count) { sources[$0] }
        return true
    }

    func dropFiles(_ providers: [NSItemProvider]) -> Bool {
        guard chat.reviewedContextDraft == nil, !locked, !providers.isEmpty else { return false }
        importFiles(count: providers.count) { index in
            let provider = providers[index]
            let isFile = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            let type = isFile ? UTType.fileURL : .image
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                    if let data { continuation.resume(returning: data) }
                    else { continuation.resume(throwing: AttachmentIssue.file) }
                }
            }
            if !isFile { return .image(data) }
            guard let url = URL(dataRepresentation: data, relativeTo: nil) else { throw AttachmentIssue.file }
            return .file(url)
        }
        return true
    }

    func importFiles(count: Int, source: @escaping @MainActor (Int) async throws -> AttachmentSource) {
        guard chat.reviewedContextDraft == nil, !locked, count > 0 else { return }
        guard count + chat.attachments.count <= Attachment.countLimit else {
            actionMessage = AttachmentIssue.limit.rawValue
            return
        }
        actionMessage = nil
        let session = chat.conversationID
        importing = Task { [self] in
            let deadline = Task { [weak self] in
                try await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                self?.cancelImport()
                self?.actionMessage = "Импорт занял слишком много времени. Проверьте файл."
            }
            defer {
                deadline.cancel()
                if !Task.isCancelled { importing = nil }
            }
            do {
                var files = chat.attachments
                for index in 0..<count {
                    try Task.checkCancellation()
                    files.append(try await source(index).read())
                    if let error = Attachment.check(files) { throw error }
                }
                guard !Task.isCancelled, chat.conversationID == session else { return }
                chat.attachments = files
            } catch {
                if !Task.isCancelled { actionMessage = (error as? AttachmentIssue ?? .invalid).rawValue }
            }
        }
    }
}

struct AttachmentInput: ViewModifier {
    let main: Client
    @State private var hovering = false
    @State private var monitor: Any?

    func body(content: Self.Content) -> some View {
        content
            .onDrop(of: [.fileURL, .image], isTargeted: $hovering, perform: main.dropFiles)
            .overlay {
                if hovering {
                    RoundedRectangle(cornerRadius: 18).stroke(Theme.accent, lineWidth: 3)
                        .padding(6).allowsHitTesting(false)
                }
            }
            .onAppear {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak main = main] event in
                    guard event.keyCode == 9, event.modifierFlags.intersection([.command, .control, .shift, .option]) == .command,
                          event.window === NSApp.mainWindow, event.window?.isKeyWindow == true,
                          event.window?.attachedSheet == nil, !event.isARepeat, let main,
                          !main.settings, !main.historyOpen, !main.libraryOpen,
                          main.pasteFiles(.general) else { return event }
                    return nil
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
                main.cancelImport()
            }
    }
}

struct AttachmentStrip: View {
    let files: [Attachment]
    var remove: ((UUID) -> Void)?
    @State private var selected: Attachment?

    var body: some View {
        if !files.isEmpty {
            ScrollView(.horizontal, showsIndicators: true) {
                HStack(spacing: 8) {
                    ForEach(files) { file in
                        HStack(spacing: 6) {
                            Button { selected = file } label: {
                                HStack(spacing: 8) {
                                    if let data = file.preview ?? file.image, let image = NSImage(data: data) {
                                        Image(nsImage: image).resizable().scaledToFill().frame(width: 50, height: 42)
                                            .clipShape(RoundedRectangle(cornerRadius: 6))
                                    } else {
                                        Image(systemName: "doc.text").font(.title2).foregroundStyle(Theme.accent)
                                    }
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: file.name).lineLimit(1).truncationMode(.middle)
                                        Text(detail(file)).foregroundStyle(Theme.secondary)
                                    }.font(.caption).frame(maxWidth: 116, alignment: .leading)
                                }
                            }.buttonStyle(.plain).help("Открыть " + file.name)
                            if let remove {
                                Button { remove(file.id) } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).accessibilityLabel("Убрать " + file.name)
                            }
                        }.padding(7).frame(height: 58)
                            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 11))
                    }
                }
            }.frame(height: 66)
            .sheet(item: $selected) { file in AttachmentDetail(file: file) }
        }
    }

    private func detail(_ file: Attachment) -> String {
        if let text = file.text { return "\(text.count) знаков" }
        if file.preview == nil { return "Миниатюра" }
        return "JPEG · \((file.image?.count ?? 0) / 1000) КБ"
    }
}

private struct AttachmentDetail: View {
    let file: Attachment
    @Environment(\.dismiss) private var dismiss
    @State private var zoom = 1.0

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text(verbatim: file.name).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                if file.image != nil {
                    Slider(value: $zoom, in: 1...4).frame(width: 120).accessibilityLabel("Масштаб")
                }
                Button { dismiss() } label: { Label("Готово", systemImage: "xmark") }
                    .buttonStyle(PlanActionStyle()).keyboardShortcut(.cancelAction)
            }
            if let data = file.image, let image = NSImage(data: data) {
                GeometryReader { geo in
                    ScrollView([.vertical, .horizontal]) {
                        Image(nsImage: image).resizable().scaledToFit()
                            .frame(width: geo.size.width * zoom, height: geo.size.height * zoom)
                    }
                }
            } else if let text = file.text {
                ScrollView {
                    Text(verbatim: text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.padding(20).frame(width: 600, height: 450).background(Theme.background)
            .dismissOnOutsideSheetClick { dismiss() }
    }
}
