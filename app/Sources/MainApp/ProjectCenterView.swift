import AppKit
import SwiftUI
import UniformTypeIdentifiers
import MainCore
import MainDomain

/// Local project workbench. It never submits a model prompt or imports
/// files without an explicit picker selection and confirmation.
struct ProjectCenterView: View {
    let main: Client
    let space: Workspace
    @State private var selectedID: UUID?
    @State private var tab: Tab = .tasks
    @State private var editor: EditorSpec?
    @State private var links: LinkRequest?
    @State private var importingFile = false
    @State private var fileTarget: ProjectItem?
    @State private var pendingFile: PendingFile?
    @State private var previewFile: ProjectTextCopy?
    @State private var deleteTarget: ProjectItem?
    @State private var error: String?
    @State private var engineeringScope: EngineeringScope?

    private struct EngineeringScope: Identifiable {
        let id = UUID()
        let profile: UUID
        let generation: Int
    }

    private enum Tab: String, CaseIterable, Identifiable {
        case tasks = "Задачи"
        case chats = "Чаты"
        case decisions = "Решения"
        case files = "Файлы"
        var id: String { rawValue }
    }
    private var allowed: Bool { !main.confidential && !main.inLab }
    private var blocked: Bool { !allowed || main.locked || space.busy || space.approval != nil }
    private var projects: [ProjectItem] { space.projects(confidential: !allowed) }
    private var selected: ProjectItem? { projects.first { $0.id == selectedID } ?? projects.first }
    private var visibleRecords: [Record] { space.operationalRecords(confidential: !allowed) }
    private var visibleChats: [SavedDialogue] { space.history(for: main.chat, confidential: !allowed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !allowed {
                Text("Центр проектов недоступен в приватном или диагностическом режиме.")
                    .foregroundStyle(Theme.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                projectStrip
                if let project = selected {
                    projectHeader(project)
                    Picker("Раздел проекта", selection: $tab) {
                        ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 13) {
                            switch tab {
                            case .tasks: taskSection(project)
                            case .chats: chatSection(project)
                            case .decisions: decisionSection(project)
                            case .files: fileSection(project)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                    }.frame(maxHeight: .infinity)
                } else {
                    Spacer()
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "folder.badge.plus").font(.largeTitle).foregroundStyle(Theme.accent)
                        Text("Создайте первый проект").font(.title2.bold())
                        Text("Задачи, чаты, решения и избранные файлы в одном месте. Связи добавляются только вручную.")
                            .foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                        Button("Новый проект") { editor = .create }.buttonStyle(.borderedProminent).disabled(blocked)
                    }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    Spacer()
                }
                if let error {
                    HStack(alignment: .top) {
                        Text(verbatim: error).font(.caption).foregroundStyle(Theme.warning).textSelection(.enabled)
                        Spacer(minLength: 0)
                        Button { self.error = nil } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.plain).accessibilityLabel("Закрыть сообщение")
                    }
                }
            }
        }
        .workspacePage().frame(maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: allowed) {
            if !allowed { editor = nil; links = nil; pendingFile = nil; previewFile = nil; deleteTarget = nil; fileTarget = nil; importingFile = false }
        }
        .onChange(of: projects.map(\.id)) { if let selectedID, !projects.contains(where: { $0.id == selectedID }) { self.selectedID = projects.first?.id } }
        .sheet(item: $engineeringScope) { scope in
            EngineeringAgentSheet(reviewer: main.engineeringReviewer, valid: {
                main.workspace === space && space.navigationIdentity == scope.profile && space.generation == scope.generation &&
                    !main.confidential && !main.inLab && !main.locked && !space.networked && !space.busy && space.approval == nil
            })
        }
        .sheet(item: $editor) { spec in
            ProjectEditorSheet(spec: spec) { title, detail in
                guard !blocked else { throw DomainError.forbidden }
                if let target = spec.target {
                    let edit: ProjectEdit
                    switch spec.kind {
                    case .project: edit = .details(title, detail)
                    case .step: edit = spec.itemID.map { .editStep($0, title) } ?? .addStep(title)
                    case .decision: edit = spec.itemID.map { .editDecision($0, title, detail) } ?? .addDecision(title, detail)
                    }
                    try mutate(target, edit)
                } else { selectedID = try space.createProject(title: title, goal: detail, confidential: !allowed) }
            }
        }
        .sheet(item: $links) { request in
            ProjectLinkSheet(kind: request.kind, entries: linkEntries(request)) { id in
                try mutate(request.target, request.kind == .records ? .linkRecord(id) : .linkChat(id))
            }
        }
        .fileImporter(isPresented: $importingFile, allowedContentTypes: [.plainText, .text, .json, .sourceCode], allowsMultipleSelection: false) { result in
            guard let target = fileTarget, !blocked else { fileTarget = nil; return }
            defer { fileTarget = nil }
            do {
                guard let url = try result.get().first else { return }
                let copy = try ProjectTextCopy.readSelected(url)
                pendingFile = PendingFile(target: target, copy: copy)
            } catch {
                self.error = "Файл не импортирован. Выберите обычный UTF-8 текст до 64 КБ без секретов, бинарных данных и ссылок."
            }
        }
        .sheet(item: $pendingFile) { request in
            ProjectFilePreview(copy: request.copy, importing: true) {
                try mutate(request.target, .addFile(request.copy))
            }
        }
        .sheet(item: $previewFile) { copy in ProjectFilePreview(copy: copy, importing: false, save: {}) }
        .confirmationDialog("Удалить проект?", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }), titleVisibility: .visible, presenting: deleteTarget) { item in
            Button("Удалить проект", role: .destructive) {
                do {
                    guard !blocked else { throw DomainError.forbidden }
                    try space.removeProject(item.id, revision: item.revision, confidential: !allowed)
                    selectedID = projects.first?.id
                } catch { self.error = Client.describe(error) }
                deleteTarget = nil
            }
            Button("Отмена", role: .cancel) { deleteTarget = nil }
        } message: { item in
            Text("Удалятся локальные шаги, решения, текстовые копии и связи «" + item.title + "». Исходные задачи, записи, чаты и файлы не удаляются.")
        }
    }

    private var projectStrip: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(projects) { item in
                        Button {
                            selectedID = item.id; error = nil
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: item.title).font(.callout.weight(.semibold)).lineLimit(1)
                                Text(item.status.rawValue).font(.caption2).foregroundStyle(Theme.secondary)
                            }.frame(minWidth: 90, alignment: .leading)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(selected?.id == item.id ? Theme.control.opacity(0.55) : Theme.panel,
                                        in: RoundedRectangle(cornerRadius: 9))
                        }.buttonStyle(.plain).accessibilityLabel(item.title)
                    }
                }
            }
            Button {
                guard !blocked, !space.networked else { return }
                engineeringScope = .init(profile: space.navigationIdentity, generation: space.generation)
            } label: { Label("Инженерный агент", systemImage: "hammer") }
                .buttonStyle(.bordered).disabled(blocked || space.networked)
                .help("Локальная изолированная инженерная задача M8.1")
                .accessibilityLabel("Открыть инженерного агента")
            Button { editor = .create } label: { Image(systemName: "plus").frame(width: 26, height: 24) }
                .buttonStyle(.bordered).help("Новый проект").accessibilityLabel("Создать проект")
                .disabled(blocked || projects.count >= 16)
        }
    }

    private func projectHeader(_ item: ProjectItem) -> some View {
        let progress = item.progress(visible: visibleRecords)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: item.title).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                    if !item.goal.isEmpty {
                        Text(verbatim: item.goal).font(.callout).foregroundStyle(Theme.secondary).lineLimit(4)
                    }
                }
                Spacer(minLength: 0)
                Menu {
                    Button("Изменить проект") { editor = .project(item) }
                    ForEach(ProjectStatus.allCases) { value in
                        Button(value.rawValue) { run(item, .status(value)) }.disabled(item.status == value)
                    }
                    Divider()
                    Button("Удалить проект", role: .destructive) { deleteTarget = item }
                } label: { Image(systemName: "ellipsis.circle").font(.title2) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(blocked)
                    .accessibilityLabel("Управление проектом")
            }
            if let fraction = progress.fraction {
                ProgressView(value: fraction).tint(Theme.signal)
                Text("\(progress.done) из \(progress.total) задач · \(Int(fraction * 100))%")
                    .font(.caption.monospacedDigit()).foregroundStyle(Theme.secondary)
            } else {
                Text("Нет доступных задач для расчёта прогресса.").font(.caption).foregroundStyle(Theme.secondary)
            }
            HStack(spacing: 10) {
                Label("\(item.chatIDs.count)", systemImage: "bubble.left.and.bubble.right")
                Label("\(item.decisions.count)", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                Label("\(item.files.count)", systemImage: "doc")
                Spacer(minLength: 0)
                Text(item.status.rawValue)
            }.font(.caption2).foregroundStyle(Theme.secondary)
            if progress.unavailableLinks > 0 {
                Text("Недоступных связей с записями: \(progress.unavailableLinks) · не учтены в прогрессе.")
                    .font(.caption2).foregroundStyle(Theme.warning)
            }
            Text("Локально, в зашифрованной базе · без отправки данных модели")
                .font(.caption2).foregroundStyle(Theme.secondary)
        }.padding(11).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private func taskSection(_ item: ProjectItem) -> some View {
        HStack {
            Text("Чек-лист проекта").font(.headline)
            Spacer()
            Button("Добавить шаг") { editor = .step(item) }.buttonStyle(.borderedProminent)
                .disabled(blocked || item.steps.count >= 100)
        }
        if item.steps.isEmpty { empty("Шаги — небольшие задачи внутри проекта, не создают общие задачи MAIN.") }
        ForEach(item.steps) { step in
            HStack(spacing: 8) {
                Button { run(item, .stepDone(step.id, !step.done)) } label: {
                    Image(systemName: step.done ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(step.done ? Theme.accent : Theme.secondary)
                }.buttonStyle(.plain).disabled(blocked).accessibilityLabel(step.done ? "Вернуть шаг в работу" : "Завершить шаг")
                Text(verbatim: step.title).strikethrough(step.done).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Menu {
                    Button("Изменить") { editor = .step(item, step) }
                    Button("Удалить шаг", role: .destructive) { run(item, .removeStep(step.id)) }
                } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .fixedSize().disabled(blocked)
            }.padding(9).background(Theme.panel.opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
        }
        HStack {
            Text("Связанные записи и задачи").font(.headline)
            Spacer(minLength: 0)
            Button("Связать…") { links = .init(target: item, kind: .records) }.buttonStyle(.bordered)
                .disabled(blocked || item.recordIDs.count >= 100)
        }.padding(.top, 5)
        if item.recordIDs.isEmpty { empty("Свяжите существующие задачи или записи. Их данные и статус не копируются.") }
        ForEach(item.recordIDs, id: \.self) { id in
            HStack {
                if let record = visibleRecords.first(where: { $0.id == id }), let draft = record.current {
                    Button { openRecord(id) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Label(draft.text, systemImage: draft.isTask ? (draft.done ? "checkmark.circle.fill" : "checklist") : "doc.text")
                                .font(.callout).multilineTextAlignment(.leading).lineLimit(2)
                            Text(draft.kind.rawValue).font(.caption2).foregroundStyle(Theme.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain).disabled(blocked)
                } else {
                    Text("Запись недоступна или удалена").font(.callout).foregroundStyle(Theme.secondary)
                    Spacer()
                }
                Button { run(item, .unlinkRecord(id)) } label: { Image(systemName: "link.badge.minus") }
                    .buttonStyle(.plain).disabled(blocked).help("Убрать связь, не удаляя оригинал").accessibilityLabel("Убрать связь с записью")
            }.padding(9).background(Theme.panel.opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    @ViewBuilder private func chatSection(_ item: ProjectItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Чаты проекта").font(.headline)
                Spacer(minLength: 0)
                Button("Связать…") { links = .init(target: item, kind: .chats) }
                    .buttonStyle(.bordered).disabled(blocked || item.chatIDs.count >= 40 || main.mode == .demo)
                Button("Новый чат") { newChat(item) }.buttonStyle(.borderedProminent)
                    .disabled(blocked || item.chatIDs.count >= 40 || main.mode == .demo)
            }
            Text("Новый чат связывается автоматически; сохраняется по обычным правилам архива MAIN. Никакой проектный текст в модель автоматически не добавляется. Выберите нужного провайдера для его архива.")
                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if item.chatIDs.isEmpty { empty("Свяжите текущую переписку или уже сохранённый чат.") }
        ForEach(item.chatIDs, id: \.self) { id in
            HStack(spacing: 9) {
                Image(systemName: "bubble.left").foregroundStyle(Theme.accent)
                if id == main.chat.conversationID && main.mode != .demo {
                    Button("Текущий чат · открыть") { main.switchChat(to: id) }
                        .buttonStyle(.plain).disabled(blocked).frame(maxWidth: .infinity, alignment: .leading)
                } else if let chat = visibleChats.first(where: { $0.id == id }) {
                    Button {
                        guard !blocked, visibleChats.contains(where: { $0.id == id }) else { return }
                        main.switchChat(to: id)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: chat.displayTitle).font(.callout).lineLimit(2)
                            Text("Сохранённый чат").font(.caption2).foregroundStyle(Theme.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain).disabled(blocked || !main.chat.provider.capabilities.ready)
                } else {
                    Text("Чат недоступен для текущего провайдера, удалён или истёк")
                        .font(.caption).foregroundStyle(Theme.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                Button { run(item, .unlinkChat(id)) } label: { Image(systemName: "link.badge.minus") }
                    .buttonStyle(.plain).disabled(blocked).help("Убрать связь, не удаляя чат").accessibilityLabel("Убрать связь с чатом")
            }.padding(9).background(Theme.panel.opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    @ViewBuilder private func decisionSection(_ item: ProjectItem) -> some View {
        HStack {
            Text("Журнал решений").font(.headline)
            Spacer()
            Button("Записать решение") { editor = .decision(item) }.buttonStyle(.borderedProminent)
                .disabled(blocked || item.decisions.count >= 40)
        }
        if item.decisions.isEmpty { empty("Сохраняйте принятые решения, причины и последствия — например ADR, результаты тестов, идеи.") }
        ForEach(item.decisions) { decision in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(verbatim: decision.title).font(.headline)
                    Spacer(minLength: 0)
                    Menu {
                        Button("Изменить") { editor = .decision(item, decision) }
                        Button("Удалить", role: .destructive) { run(item, .removeDecision(decision.id)) }
                    } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(blocked)
                }
                Text(decision.created, style: .date).font(.caption2).foregroundStyle(Theme.secondary)
                Text(verbatim: decision.detail).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }.padding(11).background(Theme.panel, in: RoundedRectangle(cornerRadius: 9))
        }
    }

    @ViewBuilder private func fileSection(_ item: ProjectItem) -> some View {
        HStack {
            Text("Локальные текстовые копии").font(.headline)
            Spacer(minLength: 0)
            Button("Выбрать файл…") { fileTarget = item; importingFile = true }.buttonStyle(.borderedProminent)
                .disabled(blocked || item.files.count >= 12)
        }
        Text("Только выбранный текстовый файл до 64 КБ, без секретов. MAIN хранит имя и текстовую копию, не путь и не исходный файл. Вы можете просмотреть её, но автоматической передачи модели нет.")
            .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
        if item.files.isEmpty { empty("Добавьте README, ADR, фрагмент кода или другую текстовую документацию.") }
        ForEach(item.files) { file in
            HStack(spacing: 8) {
                Image(systemName: "doc.text").foregroundStyle(Theme.accent)
                Button { previewFile = file } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: file.name).font(.callout).lineLimit(2)
                        Text("\(file.text.utf8.count) байт · локальная копия").font(.caption2).foregroundStyle(Theme.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain).disabled(!allowed)
                Button { run(item, .removeFile(file.id)) } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain).disabled(blocked).help("Удалить только локальную копию").accessibilityLabel("Удалить копию файла")
            }.padding(9).background(Theme.panel.opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(Theme.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
    }

    private func mutate(_ item: ProjectItem, _ edit: ProjectEdit) throws {
        guard !blocked else { throw DomainError.forbidden }
        try space.editProject(item.id, revision: item.revision, edit: edit, chat: main.chat, confidential: !allowed)
        error = nil
    }
    private func run(_ item: ProjectItem, _ edit: ProjectEdit) {
        do { try mutate(item, edit) } catch { self.error = Client.describe(error) }
    }

    private func openRecord(_ id: UUID) {
        guard !blocked, let record = visibleRecords.first(where: { $0.id == id }), let draft = record.current else { return }
        let section: LibraryModel.Section
        switch draft.kind {
        case .task: section = .tasks
        case .course: section = .study
        case .job: section = .jobs
        case .workout: section = .sport
        default: section = .memories
        }
        main.openLibrary(section)
        main.panel.select(record)
    }

    private func newChat(_ item: ProjectItem) {
        guard !blocked, item.chatIDs.count < 40, main.mode != .demo else { return }
        let old = main.chat.conversationID
        main.switchChat()
        guard main.chat.conversationID != old else { return }
        do {
            try mutate(item, .linkChat(main.chat.conversationID))
            main.actionMessage = "Новый чат связан с проектом. Контекст проекта не отправлен модели."
        } catch { main.actionMessage = "Новый чат открыт, но не связан: " + Client.describe(error) }
    }

    private func linkEntries(_ request: LinkRequest) -> [LinkEntry] {
        switch request.kind {
        case .records:
            return visibleRecords.compactMap { row in
                guard !request.target.recordIDs.contains(row.id), let data = row.current else { return nil }
                return .init(id: row.id, title: data.text, subtitle: data.kind.rawValue)
            }
        case .chats:
            var rows = visibleChats.filter { !request.target.chatIDs.contains($0.id) && $0.id != main.chat.conversationID }
                .map { LinkEntry(id: $0.id, title: $0.displayTitle, subtitle: "Сохранённый чат текущего провайдера") }
            if main.mode != .demo && !request.target.chatIDs.contains(main.chat.conversationID) {
                rows.insert(.init(id: main.chat.conversationID, title: "Текущий чат", subtitle: "Связать активный чат без передачи данных"), at: 0)
            }
            return rows
        }
    }

    // Sheet data captures the exact project revision before a mutation.
    fileprivate enum EditorKind: Equatable, Sendable { case project, step, decision }
    fileprivate struct EditorSpec: Identifiable, Sendable {
        let id = UUID()
        let kind: EditorKind
        let target: ProjectItem?
        let itemID: UUID?
        let title, detail: String
        static var create: Self { .init(kind: .project, target: nil, itemID: nil, title: "", detail: "") }
        static func project(_ item: ProjectItem) -> Self {
            .init(kind: .project, target: item, itemID: nil, title: item.title, detail: item.goal)
        }
        static func step(_ item: ProjectItem, _ step: ProjectStep? = nil) -> Self {
            .init(kind: .step, target: item, itemID: step?.id, title: step?.title ?? "", detail: "")
        }
        static func decision(_ item: ProjectItem, _ value: ProjectDecision? = nil) -> Self {
            .init(kind: .decision, target: item, itemID: value?.id, title: value?.title ?? "", detail: value?.detail ?? "")
        }
    }
    fileprivate enum LinkKind: Equatable, Sendable { case records, chats }
    fileprivate struct LinkRequest: Identifiable, Sendable {
        let id = UUID()
        let target: ProjectItem
        let kind: LinkKind
    }
    fileprivate struct LinkEntry: Identifiable, Sendable {
        let id: UUID
        let title, subtitle: String
    }
    private struct PendingFile: Identifiable, Sendable {
        let id = UUID()
        let target: ProjectItem
        let copy: ProjectTextCopy
    }
}

private struct ProjectEditorSheet: View {
    let spec: ProjectCenterView.EditorSpec
    let save: @MainActor (String, String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var detail: String
    @State private var error: String?
    init(spec: ProjectCenterView.EditorSpec, save: @escaping @MainActor (String, String) throws -> Void) {
        self.spec = spec; self.save = save
        _title = State(initialValue: spec.title); _detail = State(initialValue: spec.detail)
    }
    private var heading: String {
        switch spec.kind {
        case .project: spec.target == nil ? "Новый проект" : "Изменить проект"
        case .step: "Шаг проекта"
        case .decision: "Решение проекта"
        }
    }
    private var titleLimit: Int {
        switch spec.kind { case .project: 80; case .step: 180; case .decision: 120 }
    }
    private var detailLimit: Int { spec.kind == .project ? 1500 : 4000 }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(heading).font(.title2.bold())
            TextField("Название", text: $title).textFieldStyle(.roundedBorder)
            Text("\(title.count)/\(titleLimit)").font(.caption2).foregroundStyle(Theme.secondary)
            if spec.kind != .step {
                Text(spec.kind == .project ? "Цель и описание" : "Что решили и почему").font(.caption)
                TextEditor(text: $detail).font(.callout).scrollContentBackground(.hidden)
                    .frame(minHeight: 140).padding(6).background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
                Text("\(detail.count)/\(detailLimit)").font(.caption2).foregroundStyle(Theme.secondary)
            }
            if let error { Text(verbatim: error).font(.caption).foregroundStyle(Theme.warning) }
            HStack {
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Сохранить") {
                    do { try save(title, detail); dismiss() }
                    catch { self.error = Client.describe(error) }
                }.buttonStyle(.borderedProminent)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.count > titleLimit ||
                              detail.count > detailLimit || (spec.kind == .decision && detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }.padding(18).frame(width: 460).background(Theme.background)
    }
}

private struct ProjectLinkSheet: View {
    let kind: ProjectCenterView.LinkKind
    let entries: [ProjectCenterView.LinkEntry]
    let select: @MainActor (UUID) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(kind == .records ? "Связать запись" : "Связать чат").font(.title2.bold())
            Text("Будет сохранена лишь ссылка, не содержимое.").font(.caption).foregroundStyle(Theme.secondary)
            TextField("Поиск по названию", text: $search).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    let results = entries.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.subtitle.localizedCaseInsensitiveContains(search) }
                    ForEach(results) { item in
                        Button {
                            do { try select(item.id); dismiss() }
                            catch { self.error = Client.describe(error) }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: item.title).font(.callout).lineLimit(3)
                                Text(verbatim: item.subtitle).font(.caption2).foregroundStyle(Theme.secondary)
                            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 7))
                        }.buttonStyle(.plain)
                    }
                    if results.isEmpty { Text("Нет доступных записей или чатов.").font(.caption).foregroundStyle(Theme.secondary) }
                }
            }.frame(height: 285)
            if let error { Text(verbatim: error).font(.caption).foregroundStyle(Theme.warning) }
            Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
        }.padding(18).frame(width: 450).background(Theme.background)
    }
}

private struct ProjectFilePreview: View {
    let copy: ProjectTextCopy
    let importing: Bool
    let save: @MainActor () throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(verbatim: copy.name).font(.title2.bold())
            Text("\(copy.text.utf8.count) байт · " + (importing ? "проверьте перед сохранением" : "сохранённая копия"))
                .font(.caption).foregroundStyle(Theme.secondary)
            ScrollView {
                Text(verbatim: copy.text).font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }.frame(height: 350).background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
            if let error { Text(verbatim: error).font(.caption).foregroundStyle(Theme.warning) }
            HStack {
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if importing {
                    Button("Сохранить копию") {
                        do { try save(); dismiss() }
                        catch { self.error = Client.describe(error) }
                    }.buttonStyle(.borderedProminent)
                } else {
                    Button("Копировать текст") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(copy.text, forType: .string)
                    }.buttonStyle(.bordered)
                }
            }
        }.padding(18).frame(width: 500).background(Theme.background)
    }
}
