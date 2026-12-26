import SwiftUI
import MainCore

struct ArchiveView: View {
    @Bindable var main: Client
    let space: Workspace
    var entries: [SavedDialogue] { space.history(for: main.chat, confidential: main.confidential) }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Сохранённые диалоги").font(.title2.bold())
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
            Text("Архив остаётся на Mac на 30 дней, максимум 20 бесед. Виден только текущий режим и регистрация ChatGPT. Архив Gemini принадлежит локальному профилю, не API-ключу. Архив не используется моделью.")
                .font(.callout).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack(alignment: .top, spacing: 16) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(entries) { entry in
                            Button {
                                main.selectedDialogue = entry.id
                                main.archiveMessage = nil
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(Intent.dateText(entry.saved)).font(.caption).foregroundStyle(Theme.accent)
                                    Text(verbatim: entry.messages.first?.question ?? "").lineLimit(3).multilineTextAlignment(.leading)
                                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(width: 210)
                Divider()
                if let entry = entries.first(where: { $0.id == main.selectedDialogue }) ?? entries.first {
                    VStack(alignment: .leading, spacing: 12) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(entry.messages) { item in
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
                    Text("Нет сохранённых бесед. Обычный диалог можно сохранить после ответа модели.")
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
            Text("Войдут обычные завершённые ответы и ваши вопросы из последних 40 обменов. Команды, персонализированные ответы и приватные диалоги исключены. Срок хранения — 30 дней.")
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
