import SwiftUI
import UniformTypeIdentifiers
import MainCore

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
                Button("Открыть conversations.json…") { fileOpen = true }.disabled(loading)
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
                if let preview { Text("\(preview.candidates.count) кандидатов · \(selected.count) выбрано").font(.callout) }
            }
            if let preview {
                Text("Проверено: \(preview.examined) · пропущено: \(preview.skipped) · повторы: \(preview.duplicates) · сверх лимита: \(preview.beyondLimit)")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Старые сведения могут быть неактуальны. Отметьте только то, что хотите сохранить; ничего не перезаписывается.")
                    .font(.callout)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(preview.candidates) { entry in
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
                    Button("Сохранить выбранные (\(selected.count))") { confirming = true }
                        .buttonStyle(.borderedProminent).disabled(selected.isEmpty || loading || space.busy || space.networked)
                }
            } else {
                Spacer()
                Text("Выберите извлечённый из ZIP файл conversations.json или отдельный пронумерованный JSON экспорта. До 64 МБ на файл. Вложения и ответы ассистента не импортируются.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let message { Text(verbatim: message).font(.callout).foregroundStyle(.secondary) }
        }
        .padding(24).frame(minWidth: 650, idealWidth: 760, minHeight: 540, idealHeight: 650)
        .fileImporter(isPresented: $fileOpen, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                loading = true
                preview = nil
                selected.removeAll()
                message = nil
                Task {
                    do {
                        let found = try await Task.detached(priority: .userInitiated) {
                            let accessed = url.startAccessingSecurityScopedResource()
                            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                            let file = try FileHandle(forReadingFrom: url)
                            defer { try? file.close() }
                            let data = try file.read(upToCount: MemoryImport.byteLimit + 1) ?? Data()
                            return try MemoryImport.conversations(data)
                        }.value
                        if !Task.isCancelled { show(found) }
                    } catch { message = Client.describe(error) }
                    loading = false
                }
            case .failure(let error): message = Client.describe(error)
            }
        }
        .confirmationDialog("Сохранить \(selected.count) записей только на Mac?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Сохранить") {
                do {
                    let result = try space.importMemory(preview?.candidates.filter { selected.contains($0.id) } ?? [])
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
        selected.removeAll()
        message = value.candidates.isEmpty ? "Подходящих записей не найдено. Попробуйте проверенный список фактов." : nil
    }
}
