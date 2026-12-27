import SwiftUI
import MainCore

struct ChatRail: View {
    @Bindable var main: Client
    @State private var modules = false
    @State private var query = ""
    @State private var rename: SavedDialogue?
    @State private var name = ""
    @FocusState private var searching: Bool

    private var unavailable: Bool { main.locked || main.panel.editing || main.integrations.busy }
    private var enabled: Bool { !main.confidential && main.mode != .demo && main.workspace != nil }
    // Every section belongs to either a direct route, a module, or the base
    // footer. Do not mark the module menu active for Services or Base.
    private var moduleActive: Bool {
        main.libraryOpen && [.memories, .study, .jobs, .sport, .automations, .journal].contains(main.panel.section)
    }
    private var baseActive: Bool { main.libraryOpen && main.panel.section == .sync }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Mark().frame(width: 24)
                Text("MAIN").tracking(2.1).font(.system(size: 15, weight: .bold))
                Spacer(minLength: 0)
            }.padding(.horizontal, 6).padding(.top, 5).frame(height: 38)
            Button {
                main.switchChat()
            } label: {
                Label("Новый чат", systemImage: "plus").font(.callout.weight(.semibold))
                    .frame(maxWidth: .infinity).frame(height: 35)
                    .foregroundStyle(Theme.background).background(Theme.signal, in: RoundedRectangle(cornerRadius: 10))
            }.keyboardShortcut("n")
            // A single scrolling region for navigation and history leaves the
            // settings/voice/base footer and new-chat action pinned at all
            // supported heights. No separate nested scroll steals space.
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    VStack(alignment: .leading, spacing: 7) {
                        railLabel("ПЛАНИРОВАНИЕ")
                        VStack(spacing: 1) {
                            link(.today, "sun.max")
                            link(.tasks, "checklist").keyboardShortcut("t", modifiers: [.command, .shift])
                            link(.plan, "calendar").keyboardShortcut("p", modifiers: [.command, .shift])
                        }
                        railLabel("ПРОСТРАНСТВО").padding(.top, 4)
                        LazyVGrid(columns: [GridItem(.flexible(minimum: 65), spacing: 6),
                                            GridItem(.flexible(minimum: 65), spacing: 6)], spacing: 6) {
                            tileLink(.projects, "folder")
                            Button { modules = true } label: {
                                tile("Модули", "square.grid.2x2", active: moduleActive)
                            }.buttonStyle(WorkspaceRowButtonStyle(selected: moduleActive)).accessibilityAddTraits(moduleActive ? .isSelected : [])
                                .popover(isPresented: $modules, arrowEdge: .trailing) {
                                let entries: [(LibraryModel.Section, String)] = [
                                    (.memories, "books.vertical"), (.study, "graduationcap"), (.jobs, "briefcase"),
                                    (.sport, "figure.wrestling"), (.automations, "clock.badge.checkmark"), (.journal, "clock.arrow.circlepath")
                                ]
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(entries, id: \.0) { section, icon in
                                        Button {
                                            modules = false
                                            main.openLibrary(section)
                                        } label: { row(section.rawValue, icon, active: main.libraryOpen && main.panel.section == section) }
                                    }
                                }.frame(width: 185).padding(10).onExitCommand { modules = false }
                            }
                            if !main.confidential && !main.inLab {
                                tileLink(.integrations, "link")
                                Button { main.openWorkPair() } label: {
                                    tile("Два чата", "rectangle.split.2x1", active: main.workPairOpen && !main.libraryOpen)
                                }.buttonStyle(WorkspaceRowButtonStyle(selected: main.workPairOpen && !main.libraryOpen))
                                    .accessibilityAddTraits(main.workPairOpen && !main.libraryOpen ? .isSelected : [])
                            }
                        }
                        Menu {
                            if !main.confidential && !main.inLab && main.mode != .demo {
                                Button("Поручения") { main.voice.stop(); main.agentMissionRequest = AgentMissionRequest() }
                            }
                            Button("Инбокс мыслей") { main.voice.stop(); main.thoughtInboxRequest = ThoughtCaptureRequest() }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "bolt.horizontal").foregroundStyle(Theme.accent)
                                Text("Быстрые действия").font(.caption.weight(.medium))
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.down").font(.caption2)
                            }.padding(.horizontal, 7).frame(height: 27)
                                .foregroundStyle(Theme.secondary)
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).tint(Theme.accent)
                            .accessibilityLabel("Поручения и инбокс мыслей")
                    }.disabled(main.workspace == nil)
                    Divider()
                    HStack {
                        Text("ЧАТЫ").tracking(1.4).font(.caption.bold()).foregroundStyle(Theme.secondary)
                        Spacer()
                        Button { openArchive(nil) } label: { Image(systemName: "tray.full").frame(width: 25, height: 20) }
                            .disabled(!enabled).help("Архив и автосохранение").accessibilityLabel("Управление архивом")
                    }
                    if enabled {
                        HStack(spacing: 5) {
                            Button { searching = true } label: { Image(systemName: "magnifyingglass") }
                                .keyboardShortcut("f").accessibilityLabel("Найти чат")
                            TextField("Поиск чатов", text: $query).textFieldStyle(.plain).focused($searching)
                                .onExitCommand { query = ""; searching = false }
                            if !query.isEmpty {
                                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("Очистить поиск")
                            }
                        }.padding(7).background(Theme.background, in: RoundedRectangle(cornerRadius: 8))
                        let temporary = main.temporaryArchive.filter { $0.matches(query) }
                        let temporaryIDs = Set(main.temporaryArchive.map(\.id))
                        let entries = main.archive.filter { !temporaryIDs.contains($0.id) && $0.matches(query) }
                        LazyVStack(alignment: .leading, spacing: 4) {
                            if (main.chat.hasDraft || !main.chat.exchanges.isEmpty) && !main.archive.contains(where: { $0.id == main.chat.conversationID }) && query.isEmpty {
                                Button { main.libraryOpen = false; main.workPairOpen = false } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: String((main.chat.exchanges.first?.prompt ?? "Текущий чат").prefix(80))).lineLimit(2)
                                        Text("Текущий · ещё не в архиве").font(.caption2).foregroundStyle(Theme.secondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading).padding(7)
                                }.background(!main.libraryOpen && !main.workPairOpen ? Theme.accent.opacity(0.13) : Color.clear,
                                             in: RoundedRectangle(cornerRadius: 8))
                            }
                            ForEach(temporary) { item in
                                Button { main.switchChat(to: item.id) } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: item.displayTitle).lineLimit(2)
                                        Text(item.hasDraft ? "Черновик · временно до 15 мин" : "Временно · до 15 мин")
                                            .font(.caption2).foregroundStyle(Theme.secondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading).padding(7)
                                }.help("Открыть временный чат. Хранится только в памяти приложения.")
                            }
                            ForEach(entries) { item in
                                HStack(spacing: 4) {
                                    Button {
                                        if item.id == main.chat.conversationID { main.libraryOpen = false; main.workPairOpen = false }
                                        else if main.chat.provider.capabilities.ready && item.canResume(with: main.chat) { main.switchChat(to: item.id) }
                                        else { openArchive(item.id) }
                                    } label: {
                                        Text(verbatim: item.displayTitle).lineLimit(2).multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                    }.help(item.displayTitle)
                                    Menu {
                                        Button("Просмотреть") { openArchive(item.id) }
                                        Button("Переименовать…") { name = item.displayTitle; rename = item }
                                    } label: { Image(systemName: "ellipsis").frame(width: 22, height: 24) }
                                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                        .accessibilityLabel("Действия с чатом")
                                }.padding(7).background(item.id == main.chat.conversationID && !main.libraryOpen && !main.workPairOpen ?
                                    Theme.accent.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8))
                            }
                            if entries.isEmpty && temporary.isEmpty {
                                Text(query.isEmpty ? "Пока нет чатов для этого провайдера." : "Совпадений нет. Измените запрос.")
                                    .font(.callout).foregroundStyle(Theme.secondary).padding(.vertical, 4)
                            }
                        }
                        Button { openArchive(nil) } label: {
                            let auto = main.workspace?.autoArchiveChat == true
                            Label(auto ? "Автосохранение вкл." : "Сохранить вручную", systemImage: auto ? "checkmark.shield" : "tray.and.arrow.down")
                                .foregroundStyle(auto ? Theme.accent : Theme.secondary).font(.callout)
                        }.help("Обычные завершённые ответы и локальные квитанции новых задач. Настроить хранение на Mac.")
                    } else {
                        Text(main.confidential ? "Приватный чат · история отключена" : main.workspace == nil ? "Архив недоступен" : "Архив отключён")
                            .foregroundStyle(Theme.secondary).font(.callout)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: .infinity)
            Divider()
            // Prefer a single compact row; narrow or enlarged-text layouts
            // stack the label above the icon tools rather than abbreviate it.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    settingsButton.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    footerTools.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 3) {
                    settingsButton
                    footerTools
                }
            }.padding(.vertical, 2)
        }.padding(.horizontal, 12).padding(.bottom, 12)
        .buttonStyle(.plain).disabled(unavailable)
        .background(Theme.rail.ignoresSafeArea())
        .alert("Переименовать чат", isPresented: present($rename), presenting: rename) { item in
            TextField("До 80 символов", text: $name)
            Button("Отмена", role: .cancel) {}
            Button("Сохранить") {
                do {
                    try main.workspace?.renameDialogue(item.id, name: name, chat: main.chat, confidential: main.confidential)
                    query = ""
                } catch { main.actionMessage = Client.describe(error) }
            }.disabled(!(1...80).contains(name.trimmingCharacters(in: .whitespacesAndNewlines).count))
        }

    }

    private var settingsButton: some View {
        Button { main.openSettings() } label: {
            Label("Настройки", systemImage: "gearshape").font(.callout.weight(.medium))
                .fixedSize(horizontal: true, vertical: false).frame(minHeight: 24)
        }
    }

    private var footerTools: some View {
        HStack(spacing: 4) {
            Button { main.openCommandPalette() } label: {
                Image(systemName: "magnifyingglass.circle").frame(width: 22, height: 24)
            }.help("Палитра команд · ⌘K").accessibilityLabel("Палитра команд")
            Button { main.voice.stop(); main.voiceSettings = true } label: {
                Image(systemName: "waveform").frame(width: 22, height: 24)
            }.help("Голос и микрофон").accessibilityLabel("Голос и микрофон")
            Button { main.openLibrary(.sync) } label: {
                Image(systemName: main.workspace?.queue.isEmpty == false ? "clock.badge.exclamationmark" : "internaldrive")
                    .foregroundStyle(baseActive ? Theme.signal :
                        main.workspace?.connected == true && main.workspace?.queue.isEmpty == true ? Theme.secondary : Theme.warning)
                    .frame(width: 22, height: 24)
                    .background(baseActive ? Theme.accent.opacity(0.13) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5))
            }.help("База и очередь изменений").accessibilityLabel("База и очередь")
                .accessibilityAddTraits(baseActive ? .isSelected : [])
        }
    }

    private func present(_ item: Binding<SavedDialogue?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    private func openArchive(_ id: UUID?) {
        main.voice.stop()
        main.selectedDialogue = id ?? main.chat.conversationID
        main.archiveMessage = nil
        main.historyOpen = true
    }

    private func railLabel(_ title: String) -> some View {
        Text(title).font(.system(size: 10, weight: .semibold)).tracking(0.5)
            .foregroundStyle(Theme.secondary).padding(.leading, 5)
            .accessibilityAddTraits(.isHeader)
    }

    private func tileLink(_ section: LibraryModel.Section, _ icon: String) -> some View {
        let active = main.libraryOpen && main.panel.section == section
        return Button { main.openLibrary(section) } label: {
            tile(section.rawValue, icon, active: active)
        }.buttonStyle(WorkspaceRowButtonStyle(selected: active))
            .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func tile(_ title: String, _ icon: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(active ? Theme.signal : Theme.accent)
                .accessibilityHidden(true)
            Text(title).font(.caption.weight(.medium))
                .lineLimit(1).minimumScaleFactor(0.78)
                .foregroundStyle(active ? Color.primary : Theme.secondary)
        }.padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: 34)
            .background(Theme.panel.opacity(0.62), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
    }

    private func link(_ section: LibraryModel.Section, _ icon: String) -> some View {
        Button { main.openLibrary(section) } label: {
            row(section.rawValue, icon, active: main.libraryOpen && main.panel.section == section)
        }.accessibilityAddTraits(main.libraryOpen && main.panel.section == section ? .isSelected : [])
    }

    private func row(_ title: String, _ icon: String, active: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(active ? Theme.signal : Theme.accent).frame(width: 18)
            Text(title).font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            Spacer()
            if icon == "square.grid.2x2" { Image(systemName: "chevron.down").font(.caption) }
        }.padding(.horizontal, 8).frame(height: 29)
            .foregroundStyle(active ? Color.primary : Theme.secondary)
            .background(active ? Theme.accent.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .leading) {
                Capsule().fill(active ? Theme.signal : .clear).frame(width: 3, height: 18)
            }.contentShape(Rectangle())
    }
}
struct ArchiveView: View {
    @Bindable var main: Client
    let space: Workspace
    @State private var search = ""
    @State private var renameTarget: UUID?
    @State private var renameText = ""
    @State private var renaming = false
    var entries: [SavedDialogue] { space.history(for: main.chat, confidential: main.confidential).filter { $0.matches(search) } }
    private var selected: SavedDialogue? { entries.first(where: { $0.id == main.selectedDialogue }) ?? entries.first }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("История чатов").font(.title2.bold())
                Text(main.mode.rawValue).foregroundStyle(Theme.secondary)
                Spacer()
                Button("Сохранить текущий…") { main.savingHistory = true }
                    .disabled(SavedDialogue.stored(main.chat, confidential: main.confidential).isEmpty)
                Button("Готово") { main.historyOpen = false }.keyboardShortcut(.cancelAction)
            }
            Toggle("Автосохранение обычных диалогов на Mac", isOn: Binding(
                get: { space.autoArchiveChat }, set: { enabled in
                    do {
                        try space.setAutoArchiveChat(enabled)
                        if enabled { try space.autoArchive(main.chat, confidential: main.confidential) }
                        main.archiveMessage = enabled ? "Автосохранение включено." : "Автосохранение выключено; существующий архив сохранён."
                    } catch { main.archiveMessage = Client.describe(error) }
                }
            )).disabled(main.confidential || main.locked)
            Text("30 дней · 20 чатов · 4 МБ. Завершённые обычные ответы, миниатюры, текст файлов и квитанции новых задач. Квитанции не передаются модели; личный контекст и черновики исключены.")
                .font(.callout).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Поиск по чатам", text: $search)
                        .textFieldStyle(.roundedBorder)
                    Text("Чатов · \(entries.count)").font(.caption).foregroundStyle(Theme.secondary)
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
                }.frame(width: 180)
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
                                main.switchChat(to: entry.id)
                            }.disabled(!main.chat.provider.capabilities.ready || main.locked || !entry.canResume(with: main.chat))
                            .help("Восстановить чат локально; последующие запросы могут включать предыдущие реплики")
                        }
                        if main.mode == .openrouter {
                            Text(entry.boundOpenRouterModelID.map { "Модель этого чата: " + $0 } ?? "Модель старого архива не определена однозначно")
                                .font(.caption).foregroundStyle(Theme.secondary)
                            if !entry.canResume(with: main.chat) {
                                Text(entry.boundOpenRouterModelID == nil ? "Модель старого архива не определена. Чат доступен только для чтения и копирования." : "Архив доступен для чтения и копирования. Для продолжения выберите ту же проверенную бесплатную модель; другой модели реплики не передаются.")
                                    .font(.caption).foregroundStyle(Theme.warning)
                            }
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
        }.padding(24).frame(width: 620, height: 468).background(Theme.background)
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
            Text("Войдут миниатюры, извлечённые тексты, обычные завершённые ответы, локальные квитанции новых задач и ваши вопросы из последних 40 допустимых обменов. Квитанции не будут отправлены модели. Персонализированные ответы и приватные диалоги исключены. Срок хранения — 30 дней.")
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
        .alert("Удалить сохранённую беседу?", isPresented: $main.deletingHistory) {
            Button("Отмена", role: .cancel) {}
            Button("Удалить", role: .destructive) {
                guard let id = main.selectedDialogue else { return }
                do {
                    try space.removeDialogue(id, chat: main.chat, confidential: main.confidential)
                    main.chat.discardTemporaryChat(id)
                    main.selectedDialogue = nil
                    main.archiveMessage = "Беседа удалена из архива."
                } catch { main.archiveMessage = Client.describe(error) }
            }
        }
    }
}
