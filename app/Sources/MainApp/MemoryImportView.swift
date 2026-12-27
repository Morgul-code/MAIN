import SwiftUI
import UniformTypeIdentifiers
import MainCore
import MainDomain

/// Standalone local import sheet; the library shell supplies the entry point.
struct MemoryImportView: View {
    let space: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var pasted = ""
    @State private var preview: MemoryImportPreview?
    @State private var selected = Set<UUID>()
    @State private var fileOpen = false
    @State private var loading = false
    @State private var message: String?
    @State private var confirming = false
    @State private var filter = ""
    @State private var category: MemoryCategory?
    @State private var importTask: Task<Void, Never>?
    @State private var importTicket = UUID()

    private var allowed: Bool { !space.networked && !space.busy && space.grants.memory }
    private var visible: [MemoryImportCandidate] {
        MemoryImport.matching(preview?.candidates ?? [], query: filter, category: category, blocked: space.grants.blockedWrites)
    }
    private var selectedAllowed: [MemoryImportCandidate] {
        MemoryImport.matching(preview?.candidates ?? [], query: "", category: nil, blocked: space.grants.blockedWrites)
            .filter { selected.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Импорт памяти ChatGPT").font(.title2.bold())
                    Text("Только на этом Mac. Ни архив, ни найденные факты не отправляются модели.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).accessibilityLabel("Закрыть").keyboardShortcut(.cancelAction)
            }
            HStack {
                Button("Открыть JSON экспорта…") { fileOpen = true }.disabled(loading)
                Link("Как выгрузить ChatGPT", destination: URL(string: "https://help.openai.com/en/articles/7260999-exporting-your-chatgpt-history-and-data")!)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
            }
            Text("Или вставьте отредактированный список личных фактов: одна запись на строку.")
                .font(.callout)
            TextEditor(text: $pasted)
                .font(.body).frame(height: 80)
                .border(.secondary.opacity(0.35))
            HStack {
                Button("Разобрать список") {
                    do { show(try MemoryImport.curated(pasted)) }
                    catch { message = Client.describe(error) }
                }.disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || loading)
                Spacer()
                if let preview { Text("\(preview.candidates.count) кандидатов · \(selectedAllowed.count) выбрано").font(.callout) }
            }
            if let preview {
                Text("Проверено: \(preview.examined) · пропущено: \(preview.skipped) · повторы: \(preview.duplicates) · сверх лимита: \(preview.beyondLimit)")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Старые сведения могут быть неактуальны. Отметьте только то, что хотите сохранить; ничего не перезаписывается.")
                    .font(.callout)
                HStack {
                    TextField("Поиск по найденным фактам", text: $filter).textFieldStyle(.roundedBorder)
                    Picker("Категория", selection: $category) {
                        Text("Все").tag(nil as MemoryCategory?)
                        ForEach(MemoryCategory.allCases, id: \.self) { value in Text(value.rawValue).tag(Optional(value)) }
                    }.frame(maxWidth: 200)
                }
                HStack {
                    Button("Выбрать видимые (\(visible.count))") { selected.formUnion(visible.map(\.id)) }
                        .disabled(visible.isEmpty || !allowed)
                    Button("Снять видимые") { selected.subtract(visible.map(\.id)) }
                        .disabled(visible.isEmpty)
                    Spacer()
                    Text("Показано \(visible.count) из \(preview.candidates.count)").font(.caption).foregroundStyle(Theme.secondary)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(visible) { entry in
                            Toggle(isOn: Binding(get: { selected.contains(entry.id) }, set: {
                                if $0 { selected.insert(entry.id) } else { selected.remove(entry.id) }
                            })) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: entry.text).fixedSize(horizontal: false, vertical: true)
                                    Text(entry.category.rawValue + " · " + entry.observed.formatted(date: .abbreviated, time: .omitted))
                                        .font(.caption).foregroundStyle(.secondary)
                                    if let title = entry.conversation {
                                        Text(verbatim: title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }.toggleStyle(.checkbox)
                            Divider()
                        }
                    }
                }
                HStack {
                    Button("Снять выбор") { selected.removeAll() }
                    Spacer()
                    Button("Сохранить выбранные (\(selectedAllowed.count))") { confirming = true }
                        .buttonStyle(.borderedProminent).disabled(selectedAllowed.isEmpty || loading || !allowed)
                }
            } else {
                Spacer()
                Text("Выберите до четырёх извлечённых из ZIP JSON-файлов conversations. До 64 МБ на файл и 128 МБ суммарно. Вложения и ответы ассистента не импортируются.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let message { Text(verbatim: message).font(.callout).foregroundStyle(.secondary) }
        }
        .padding(24).frame(minWidth: 650, idealWidth: 760, minHeight: 540, idealHeight: 650)
        .fileImporter(isPresented: $fileOpen, allowedContentTypes: [.json], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                guard (1...4).contains(urls.count), !loading else {
                    message = "Выбери от одного до четырёх JSON-файлов."
                    return
                }
                loading = true
                preview = nil
                selected.removeAll()
                message = nil
                importTicket = UUID()
                let ticket = importTicket
                importTask = Task {
                    defer { if importTicket == ticket { loading = false; importTask = nil } }
                    do {
                        let worker = Task.detached(priority: .userInitiated) {
                            var previews: [MemoryImportPreview] = [], total = 0
                            for url in urls {
                                try Task.checkCancellation()
                                guard url.isFileURL, url.pathExtension.lowercased() == "json" else { throw DomainError.invalid }
                                let accessed = url.startAccessingSecurityScopedResource()
                                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                                let file = try FileHandle(forReadingFrom: url)
                                defer { try? file.close() }
                                var data = Data()
                                while true {
                                    try Task.checkCancellation()
                                    let piece = try file.read(upToCount: 65_536) ?? Data()
                                    if piece.isEmpty { break }
                                    guard data.count <= MemoryImport.byteLimit - piece.count,
                                          total <= 2 * MemoryImport.byteLimit - piece.count else { throw DomainError.limit }
                                    data.append(piece); total += piece.count
                                }
                                previews.append(try MemoryImport.conversations(data))
                            }
                            return try MemoryImport.combine(previews)
                        }
                        let found = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                        if !Task.isCancelled, importTicket == ticket { show(found) }
                    } catch { if !Task.isCancelled, importTicket == ticket { message = Client.describe(error) } }
                }
            case .failure(let error): message = Client.describe(error)
            }
        }
        .onDisappear { importTicket = UUID(); importTask?.cancel(); importTask = nil; loading = false }
        .confirmationDialog("Сохранить \(selectedAllowed.count) записей только на Mac?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Сохранить") {
                do {
                    let result = try space.importMemory(selectedAllowed)
                    message = "Сохранено: \(result.saved). Уже существовало: \(result.duplicates)."
                    preview = nil
                    selected.removeAll()
                    pasted = ""
                } catch { message = Client.describe(error) }
            }
            Button("Отмена", role: .cancel) {}
        }
    }

    private func show(_ value: MemoryImportPreview) {
        preview = value
        filter = ""; category = nil
        selected.removeAll()
        message = value.candidates.isEmpty ? "Подходящих записей не найдено. Попробуйте проверенный список фактов." : nil
    }
}
