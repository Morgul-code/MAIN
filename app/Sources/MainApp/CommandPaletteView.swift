import SwiftUI
import MainCore

/// Local navigation and history search. No action here sends a message or
/// changes workspace data; selecting a chat only opens its archived preview.
struct CommandPaletteView: View {
    @Bindable var main: Client
    @State private var query = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private struct Entry: Identifiable {
        let title: String
        let detail: String
        let icon: String
        let action: @MainActor () -> Void
        var id: String { title }
    }

    private var entries: [Entry] {
        var result: [Entry] = [
            .init(title: "Открыть текущий чат", detail: "Вернуться к текущей переписке", icon: "bubble.left") {
                main.workPairOpen = false; main.libraryOpen = false
            },
            .init(title: "Модели и голос", detail: "Настройки подключения", icon: "gearshape") { main.openSettings() },
            .init(title: "Справка", detail: "Примеры команд MAIN", icon: "questionmark.circle") { main.showCommandHelp() }
        ]
        if !main.confidential && !main.inLab {
            result.append(.init(title: "Два чата", detail: "Две независимые панели в главном окне", icon: "rectangle.split.2x1") { main.openWorkPair() })
        }
        if main.workspace != nil {
            result.insert(.init(title: "Сегодня", detail: "План текущего дня и ближайшие дела", icon: "sun.max") {
                main.openLibrary(.today)
            }, at: 0)
            if !main.confidential && !main.inLab && main.mode != .demo {
                result.append(.init(title: "Поручения", detail: "Разобрать и выполнить несколько локальных шагов", icon: "checklist.checked") {
                    main.voice.stop(); main.agentMissionRequest = AgentMissionRequest()
                })
                result.append(.init(title: "Сервисы агента", detail: "Разрешённое чтение Gmail, Todoist и календаря", icon: "link.badge.plus") {
                    main.voice.stop(); main.agentServiceReadRequest = AgentServiceReadRequest(source: .gmail)
                })
                result.append(.init(title: "Действия с сервисами", detail: "Записать задачу, завершить Todoist или добавить календарное событие", icon: "checkmark.shield") {
                    main.voice.stop(); main.agentServiceWriteRequest = AgentServiceWriteRequest(kind: .todoistCreate)
                })
                result.append(.init(title: "Google Drive", detail: "Просмотр и поиск метаданных выбранного аккаунта", icon: "folder.badge.person.crop") {
                    main.voice.stop(); main.driveMetadataOpen = true
                })
                result.append(.init(title: "Cloudflare GPT-OSS", detail: "Отдельный диалог Workers Free · 20B/120B", icon: "cloud") {
                    main.voice.stop(); main.cloudflarePreviewOpen = true
                })
                result.append(.init(title: "Изображение Cloudflare", detail: "FLUX.2 · Worker Free preview, 1024×1024", icon: "photo.on.rectangle") {
                    main.voice.stop(); main.imagePrompt = ""; main.cloudflareImageOpen = true
                })
                result.append(.init(title: "Создать изображение", detail: "Локальный предпросмотр FLUX.2", icon: "photo.badge.plus") {
                    main.voice.stop(); main.imagePrompt = ""; main.localImageOpen = true
                })
            }
            result.append(.init(title: "Инбокс мыслей", detail: "Записать идею, дело или событие", icon: "tray.and.arrow.down") {
                main.voice.stop(); main.thoughtInboxRequest = ThoughtCaptureRequest()
            })
            let modules: [(LibraryModel.Section, String, String)] = [
                (.projects, "Чаты, решения и задачи проекта", "folder"), (.automations, "Расписания локальных проверок", "clock.badge.checkmark"),
                (.plan, "Дневное и недельное расписание", "calendar"),
                (.tasks, "Задачи и сроки", "checklist"), (.memories, "Локальная память", "books.vertical"),
                (.study, "Учёба и оценки", "graduationcap"), (.jobs, "Карьера и отклики", "briefcase"),
                (.sport, "Спорт и тренировки", "figure.martial.arts"), (.journal, "История операций", "clock.arrow.circlepath"),
                (.sync, "Хранение и доступ", "internaldrive")
            ]
            result.append(contentsOf: modules.map { section, detail, icon in
                Entry(title: section.rawValue, detail: detail, icon: icon) { main.openLibrary(section) }
            })
            if !main.confidential && !main.inLab {
                result.append(.init(title: "Gmail", detail: "Открыть входящие", icon: "envelope") { main.gmailDirectOpen = true })
                result.append(.init(title: "Календарь", detail: "Просмотр календарей macOS", icon: "calendar.badge.clock") { main.calendarDirectOpen = true })
                result.append(.init(title: "Сервисы", detail: "Todoist, календарь и Gmail", icon: "link") { main.openLibrary(.integrations) })
            }
        }
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.filter { value.isEmpty || ($0.title + " " + $0.detail).localizedCaseInsensitiveContains(value) }
    }

    private var matches: [SavedDialogue] {
        guard !main.confidential, !main.inLab, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let cachedIDs = Set(main.temporaryArchive.map(\.id))
        return Array(main.archive.filter { !cachedIDs.contains($0.id) && $0.matches(query) }.prefix(10))
    }

    private var temporaryMatches: [TemporaryDialogue] {
        guard !main.confidential, !main.inLab, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return main.temporaryArchive.filter { $0.matches(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(Theme.accent)
                TextField("Найти раздел, команду или чат", text: $query).font(.title3).textFieldStyle(.plain).focused($focused)
                    .onSubmit {
                        if let first = entries.first { run(first.action) }
                        else if let chat = temporaryMatches.first { run { main.switchChat(to: chat.id) } }
                        else if let chat = matches.first { openArchive(chat) }
                    }
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(RoundButton()).keyboardShortcut(.cancelAction).accessibilityLabel("Закрыть палитру")
            }.padding(14).background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    if !entries.isEmpty {
                        Text("РАЗДЕЛЫ").font(.caption.weight(.semibold)).foregroundStyle(Theme.secondary).padding(.bottom, 4)
                        ForEach(entries) { item in
                            Button { run(item.action) } label: { row(item.title, item.detail, item.icon) }.buttonStyle(WorkspaceRowButtonStyle())
                        }
                    }
                    if !temporaryMatches.isEmpty || !matches.isEmpty {
                        Text("НАЙДЕННЫЕ ЧАТЫ").font(.caption.weight(.semibold)).foregroundStyle(Theme.secondary).padding(.top, 12)
                        ForEach(temporaryMatches) { item in
                            Button { run { main.switchChat(to: item.id) } } label: { row(item.displayTitle, "Временный чат · 15 минут", "clock") }.buttonStyle(WorkspaceRowButtonStyle())
                        }
                        ForEach(matches) { item in
                            Button { openArchive(item) } label: { row(item.displayTitle, "Локальный архив · предпросмотр", "text.bubble") }.buttonStyle(WorkspaceRowButtonStyle())
                        }
                    }
                    if entries.isEmpty && matches.isEmpty && temporaryMatches.isEmpty {
                        DashboardEmpty(title: "Ничего не найдено", subtitle: "Попробуйте другое название или фразу из сохранённой переписки.", icon: "magnifyingglass")
                    }
                }
            }
            Text("⌘K · поиск по локальным разделам и сохранённым чатам · Esc закрыть").font(.caption).foregroundStyle(Theme.secondary)
        }.padding(20).frame(minWidth: 430, idealWidth: 560, minHeight: 420, idealHeight: 550)
            .background(Theme.background).onAppear { focused = true }
            .dismissOnOutsideSheetClick { dismiss() }
    }

    private func row(_ title: String, _ detail: String, _ icon: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.accent).frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).font(.headline).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.right").font(.caption).foregroundStyle(Theme.secondary)
        }.padding(10).background(Theme.panel.opacity(0.65), in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
    }

    private func openArchive(_ item: SavedDialogue) {
        run {
            guard main.archive.contains(where: { $0.id == item.id }) else { return }
            main.selectedDialogue = item.id
            main.archiveMessage = nil
            main.historyOpen = true
        }
    }

    private func run(_ action: @escaping @MainActor () -> Void) {
        dismiss()
        // Let the palette close before opening another sheet (e.g. settings).
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            guard !main.locked, !main.panel.editing, !main.integrations.busy else { return }
            action()
        }
    }
}
