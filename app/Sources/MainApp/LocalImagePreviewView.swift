import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MainCore

/// Standalone local preview. Does not read chat, memory, attachments, profile
/// secrets or use a LocalProvider/Gemini/OpenAI model to rewrite the prompt.
@MainActor
struct LocalImagePreviewView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var prepared = false
    @State private var result: Data?
    @State private var seed: UInt32?
    @State private var job: Task<Void, Never>?
    @State private var isCancelling = false
    @State private var message: String?
    @State private var export = false
    private var validPrompt: Bool { (try? LocalImageRequest(prompt, seed: 1)) != nil }

    init(prompt: String = "") { _prompt = State(initialValue: prompt) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Создать изображение").font(.title2.bold())
                    Text("FLUX.2 Klein 4B Q4 · локальный preview").foregroundStyle(Theme.accent).font(.callout)
                }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).accessibilityLabel("Закрыть").keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: prepared ? "checkmark.circle" : "exclamationmark.triangle").foregroundStyle(prepared ? Theme.accent : Theme.warning)
                        Text(prepared ? "Файлы найдены. Контрольные суммы и изоляция будут проверены перед запуском." : "Runtime и закреплённые веса пока не готовы.")
                            .font(.callout)
                        Spacer(minLength: 0)
                        Button("Обновить статус") { prepared = LocalImageRuntime.visiblyPrepared }.disabled(job != nil)
                    }
                    DisclosureGroup("Как подготовить локальный режим") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Подготовка выполняется отдельно, один раз, по инструкции docs/M6_LOCAL_IMAGE.md в репозитории MAIN. Нужны Python 3.13, MFLUX 0.25.0 и точная Q4-версия весов. Приложение само ничего не устанавливает и не скачивает.")
                            Text(verbatim: LocalImageRuntime.root.path).textSelection(.enabled).font(.caption.monospaced())
                            HStack {
                                Button("Скопировать путь") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(LocalImageRuntime.root.path, forType: .string)
                                }
                                Link("MFLUX 0.25.0", destination: URL(string: "https://github.com/mflux-community/mflux/releases/tag/v.0.25.0")!)
                                Link("Модель Q4", destination: URL(string: "https://huggingface.co/mflux-community/flux2-klein-4b-mflux-q4")!)
                            }
                        }.font(.callout).foregroundStyle(Theme.secondary).padding(.top, 5)
                    }
                    Text("Один PNG · 512×512 · 4 шага · может занять несколько минут. Лучше освободить память и приостановить локальную модель. Промпт не отправляется облаку; при отсутствии системной изоляции запуск запрещён.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                    Text("Описание изображения").font(.headline)
                    TextEditor(text: $prompt).frame(minHeight: 75, idealHeight: 105).disabled(job != nil)
                        .padding(4).background(Theme.rail, in: RoundedRectangle(cornerRadius: 8))
                    Text("\(prompt.count)/1000 символов").font(.caption).foregroundStyle(validPrompt || prompt.isEmpty ? Theme.secondary : Theme.warning)
                    HStack {
                        Button("Создать локально") { start() }.buttonStyle(.borderedProminent)
                            .disabled(job != nil || !prepared || !validPrompt)
                        if job != nil {
                            ProgressView().controlSize(.small)
                            Button(isCancelling ? "Остановка…" : "Отменить") {
                                isCancelling = true; message = "Останавливаю локальный процесс…"; job?.cancel()
                            }.disabled(isCancelling)
                        }
                        Spacer(minLength: 0)
                        Button("Сохранить PNG…") { export = true }.disabled(result == nil || job != nil)
                    }
                    if let message { Text(verbatim: message).font(.callout).foregroundStyle(Theme.secondary) }
                    if let result, let image = NSImage(data: result) {
                        Image(nsImage: image).resizable().interpolation(.medium).aspectRatio(contentMode: .fit)
                            .frame(maxWidth: 512, maxHeight: 512).frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .accessibilityLabel("Локально созданное изображение")
                        if let seed { Text("512×512 · seed \(seed) · локальный предпросмотр").font(.caption).foregroundStyle(Theme.secondary) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(20).frame(minWidth: 610, idealWidth: 740, minHeight: 470, idealHeight: 650).background(Theme.background)
        .onAppear { prepared = LocalImageRuntime.visiblyPrepared }
        .onDisappear { job?.cancel(); prompt = ""; result = nil; seed = nil }
        .fileExporter(isPresented: $export, document: result.map { LocalImagePNGDocument(data: $0) },
                      contentType: .png, defaultFilename: "MAIN-image-\(seed ?? 0)") { outcome in
            switch outcome {
            case .success: message = "PNG сохранён в выбранное место."
            case .failure: message = "Сохранение не подтверждено. Изображение остаётся в предпросмотре."
            }
        }
    }

    private func start() {
        guard prepared, job == nil, let request = try? LocalImageRequest(prompt) else { return }
        result = nil; seed = nil; isCancelling = false
        message = "Проверяю контрольные суммы runtime и модели. Затем — проверка сетевой изоляции и один запуск."
        let pipeline = LocalImagePipeline(runner: LocalImageProcessRunner(), verify: LocalImageRuntime.verify, validatePNG: LocalImagePNG.sanitize)
        job = Task { @MainActor in
            defer { job = nil; isCancelling = false }
            do {
                let pixels = try await pipeline.generate(request, root: LocalImageRuntime.root,
                    home: FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath())
                try Task.checkCancellation()
                result = pixels; seed = request.seed
                message = "Готово. Проверенный PNG 512×512 можно сохранить вручную."
            } catch is CancellationError {
                message = "Отменено. Результат не сохранён."
            } catch {
                message = (error as? LocalImageIssue)?.label ?? "Локальная проверка не завершена. Генерация или сохранение не подтверждены."
            }
        }
    }
}

private struct LocalImagePNGDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.png] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
