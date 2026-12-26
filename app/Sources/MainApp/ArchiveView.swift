import SwiftUI
import MainCore

struct ArchiveView: View {
    @Bindable var main: Client
    let space: Workspace
    @State private var search = ""
    @State private var renameTarget: UUID?
    @State private var renameText = ""
    @State private var renaming = false
    @State private var resumeTarget: UUID?
    @State private var resuming = false
    var entries: [SavedDialogue] { space.history(for: main.chat, confidential: main.confidential).filter { $0.matches(search) } }
    private var selected: SavedDialogue? { entries.first(where: { $0.id == main.selectedDialogue }) ?? entries.first }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("История чатов").font(.title2.bold())
                Text(main.mode.rawValue).foregroundStyle(Theme.secondary)
                Spacer()
                Button("Сохранить текущий…") { main.savingHistory = true }
                    .disabled(SavedDialogue.eligible(main.chat, confidential: main.confidential).isEmpty)
                Button("Готово") { main.historyOpen = false }.keyboardShortcut(.cancelAction)
            }
            Toggle("Автоматически сохранять завершённые обычные диалоги на Mac", isOn: Binding(
                get: { space.autoArchiveChat }, set: { enabled in
                    do {
                        try space.setAutoArchiveChat(enabled)
                        if enabled { try space.autoArchive(main.chat, confidential: main.confidential) }
                        main.archiveMessage = enabled ? "Автосохранение включено." : "Автосохранение выключено; существующий архив сохранён."
                    } catch { main.archiveMessage = Client.describe(error) }
                }
            )).disabled(main.confidential || main.locked)
            Text("История хранится на Mac 30 дней, максимум 20 бесед. Сохраняются завершённые ответы, миниатюры и извлечённый текст. Старые вложения повторно не отправляются.")
                .font(.callout).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Поиск по чатам", text: $search)
                        .textFieldStyle(.roundedBorder)
                    Text("\(entries.count) бесед").font(.caption).foregroundStyle(Theme.secondary)
                    ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(entries) { entry in
                            Button {
                                main.selectedDialogue = entry.id
                                main.archiveMessage = nil
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(Intent.dateText(entry.saved)).font(.caption).foregroundStyle(Theme.accent)
                                    Text(verbatim: entry.displayTitle).font(.callout.weight(.medium)).lineLimit(3).multilineTextAlignment(.leading)
                                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(selected?.id == entry.id ? Theme.accent.opacity(0.13) : Theme.panel, in: RoundedRectangle(cornerRadius: 10))
                            }.buttonStyle(.plain)
                        }
                    }
                    }
                }.frame(width: 230)
                Divider()
                if let entry = selected {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(verbatim: entry.displayTitle).font(.headline).lineLimit(2)
                            Spacer()
                            Button {
                                renameTarget = entry.id; renameText = entry.displayTitle; renaming = true
                            } label: { Image(systemName: "pencil") }
                            .help("Переименовать чат")
                            Button("Продолжить") {
                                resumeTarget = entry.id; resuming = true
                            }.disabled(!main.chat.provider.capabilities.ready || main.locked)
                            .help("Восстановить чат локально; последующие запросы могут включать предыдущие реплики")
                        }
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(entry.messages) { item in
                                    AttachmentStrip(files: item.files ?? [])
                                    Text(verbatim: item.question).foregroundStyle(Theme.accent)
                                    Text("Совет модели · без выполнения действий").font(.caption).foregroundStyle(Theme.secondary)
                                    Text(verbatim: item.answer)
                                    Divider()
                                }
                            }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        HStack {
                            Text("До " + Intent.dateText(entry.expires)).font(.caption).foregroundStyle(Theme.secondary)
                            Spacer()
                            Button("Удалить…", role: .destructive) {
                                main.selectedDialogue = entry.id
                                main.deletingHistory = true
                            }
                        }
                    }
                } else {
                    Text(search.isEmpty ? "Нет сохранённых бесед. Включите автосохранение или сохраните текущий чат." : "Ничего не найдено.")
                        .foregroundStyle(Theme.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if let message = main.archiveMessage { Text(verbatim: message).font(.caption).foregroundStyle(Theme.accent) }
        }.padding(24).frame(width: 760, height: 480).background(Theme.background)
        .alert("Сохранить на этом Mac?", isPresented: $main.savingHistory) {
            Button("Отмена", role: .cancel) {}
            Button("Сохранить") {
                do {
                    try space.archive(main.chat, confidential: main.confidential)
                    main.selectedDialogue = nil
                    main.archiveMessage = "Диалог сохранён."
                } catch { main.archiveMessage = Client.describe(error) }
            }
        } message: {
            Text("Войдут миниатюры, извлечённые тексты, обычные завершённые ответы и ваши вопросы из последних 40 обменов. Команды, персонализированные ответы и приватные диалоги исключены. Срок хранения — 30 дней.")
        }
        .alert("Название чата", isPresented: $renaming) {
            TextField("Название", text: $renameText)
            Button("Отмена", role: .cancel) { renameTarget = nil }
            Button("Сохранить") {
                guard let id = renameTarget else { return }
                do {
                    try space.renameDialogue(id, name: renameText, chat: main.chat, confidential: main.confidential)
                    main.selectedDialogue = id
                    main.archiveMessage = "Название сохранено."
                } catch { main.archiveMessage = Client.describe(error) }
                renameTarget = nil
            }
        } message: { Text("До 80 символов. Название хранится только локально.") }
        .alert("Продолжить этот чат?", isPresented: $resuming) {
            Button("Отмена", role: .cancel) { resumeTarget = nil }
            Button("Продолжить") {
                guard let id = resumeTarget else { return }
                do {
                    // Avoid discarding the active chat if autosave was explicitly enabled.
                    try space.autoArchive(main.chat, confidential: main.confidential)
                    try space.resumeDialogue(id, chat: main.chat, confidential: main.confidential)
                    main.conversation = Conversation()
                    main.selectedDialogue = nil
                    main.archiveMessage = nil
                    main.historyOpen = false
                } catch { main.archiveMessage = Client.describe(error) }
                resumeTarget = nil
            }
        } message: {
            Text("Текущий черновик и несохранённая переписка будут заменены. Восстановление не отправляет запрос. При следующей отправке выбранная модель может получить до четырёх предыдущих пар реплик из этого чата. Для Gemini используйте только неперсональный текст.")
        }
        .alert("Удалить сохранённую беседу?", isPresented: $main.deletingHistory) {
            Button("Отмена", role: .cancel) {}
            Button("Удалить", role: .destructive) {
                guard let id = main.selectedDialogue else { return }
                do {
                    try space.removeDialogue(id, chat: main.chat, confidential: main.confidential)
                    main.selectedDialogue = nil
                    main.archiveMessage = "Беседа удалена из архива."
                } catch { main.archiveMessage = Client.describe(error) }
            }
        }
    }
}
