import SwiftUI
import UniformTypeIdentifiers
import MainCore

/// Real, read-only preview, explicitly separate from simulated engineering
/// plans. No background scan, model context, project import, archive or save.
@MainActor struct EngineeringReadInspectorView: View {
    let space: Workspace
    let confidential: Bool
    @State private var session = EngineeringReadSession()
    @State private var projectID: UUID?
    @State private var pickerProject: UUID?
    @State private var pickerProfile: UUID?
    @State private var pickFolder = false
    @State private var issue: String?
    @State private var filter = ""

    private var available: Bool {
        !confidential && !space.networked && !space.busy && space.approval == nil
    }
    private var projects: [ProjectItem] { available ? space.projects(confidential: false) : [] }
    private struct ScopeKey: Hashable {
        let profile: UUID
        let available: Bool
        let projects: Set<UUID>
    }
    private var scopeKey: ScopeKey {
        .init(profile: space.navigationIdentity, available: available, projects: Set(projects.map(\.id)))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                DashboardTitle(title: "Просмотр реального проекта",
                    subtitle: "Только локальные метаданные и один выбранный текстовый файл. Не инженерная симуляция.",
                    icon: "folder.badge.gearshape", tint: Theme.signal)
                DashboardTag(title: "Реальное чтение · только на Mac · 0 вызовов моделей", icon: "lock.shield")
                if !available {
                    DashboardEmpty(title: "Просмотр недоступен",
                        subtitle: "Нужен обычный локальный профиль MAIN без конфиденциального режима или текущей операции.", icon: "lock")
                } else {
                    folderControl
                    if let index = session.index, index.projectID == projectID {
                        listing(index)
                        if let preview = session.preview, preview.scopeID == index.scopeID {
                            previewPanel(preview)
                        }
                    }
                    if let issue {
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(Theme.warning)
                    }
                }
            }
            .padding(24).frame(maxWidth: 850, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .fileImporter(isPresented: $pickFolder, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            defer { pickerProject = nil; pickerProfile = nil }
            guard available, pickerProfile == space.navigationIdentity, let selected = pickerProject,
                  selected == projectID, projects.contains(where: { $0.id == selected }) else {
                revoke(); return
            }
            switch result {
            case .success(let urls):
                guard urls.count == 1, let url = urls.first else { issue = "Выбери ровно одну папку."; return }
                do {
                    try session.openSelected(url, projectID: selected, ownerConfirmed: true)
                    issue = nil
                } catch { issue = message(error) }
            case .failure:
                // No picker path, raw NSError or file contents are logged.
                issue = "Папка не выбрана или недоступна."
            }
        }
        .onChange(of: projectID) { _, _ in revoke() }
        .onChange(of: scopeKey) { old, new in
            if !new.available || old.profile != new.profile || projectID.map({ !new.projects.contains($0) }) == true {
                revoke()
                projectID = nil
            }
        }
        .onDisappear {
            revoke()
            projectID = nil
        }
    }

    private var folderControl: some View {
        DashboardCard(tint: Theme.signal, emphasized: true) {
            Text("Явный доступ только на время просмотра").font(.headline)
            Text("Сначала выбери карточку проекта MAIN, затем конкретную папку в системном окне. Список содержит только ограниченные метаданные подходящих исходников. Текст читается при отдельном выборе строки, никуда не передаётся и не сохраняется.")
                .font(.callout).foregroundStyle(Theme.secondary)
            Picker("Проект MAIN", selection: $projectID) {
                Text("Выбрать проект").tag(Optional<UUID>.none)
                ForEach(projects) { item in Text(item.title).tag(Optional(item.id)) }
            }
            HStack {
                Button(session.isOpen ? "Выбрать другую папку…" : "Выбрать папку и показать список…") {
                    guard available, let projectID, projects.contains(where: { $0.id == projectID }) else { return }
                    revoke()
                    pickerProject = projectID; pickerProfile = space.navigationIdentity
                    pickFolder = true
                }.buttonStyle(.borderedProminent).disabled(projectID == nil)
                if session.isOpen {
                    Button("Закрыть доступ") { revoke() }
                }
            }
            Text("Скрытые папки, ссылки, зависимости, подозрительные имена и неподдерживаемые форматы исключаются. Проверка текста консервативна, но не гарантирует обнаружение всех секретов. Не выбирай папки с конфиденциальными данными.")
                .font(.caption).foregroundStyle(Theme.secondary)
        }
    }

    private func listing(_ index: EngineeringReadIndex) -> some View {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = index.entries.filter { query.isEmpty || $0.relativePath.localizedCaseInsensitiveContains(query) }
        return DashboardCard {
            HStack {
                Text("Доступные текстовые файлы · \(index.entries.count)").font(.headline)
                Spacer()
                Button("Обновить список") {
                    guard available, index.projectID == projectID else { revoke(); return }
                    do { try session.refresh(projectID: index.projectID, ownerConfirmed: true); issue = nil }
                    catch { issue = message(error) }
                }
            }
            Text("Пропущено: \(index.omitted). " +
                 (index.truncated ? "Список ограничен глубиной, числом записей или доступностью подпапок." : "Показаны только разрешённые форматы."))
                .font(.caption).foregroundStyle(Theme.secondary)
            TextField("Фильтр по относительному имени", text: $filter)
                .textFieldStyle(.roundedBorder)
            if rows.isEmpty {
                Text("В пределах текущего безопасного просмотра файлы не найдены.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            } else {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(rows) { entry in
                        Button {
                            guard available, index.projectID == projectID else { revoke(); return }
                            do {
                                try session.readSelected(scopeID: index.scopeID, projectID: index.projectID,
                                                         entryID: entry.id, ownerConfirmed: true)
                                issue = nil
                            } catch { issue = message(error) }
                        } label: {
                            HStack {
                                Image(systemName: "doc.text")
                                Text(verbatim: entry.relativePath).font(.system(.callout, design: .monospaced))
                                    .lineLimit(2)
                                Spacer()
                                Text("\(entry.byteCount) Б").font(.caption).foregroundStyle(Theme.secondary)
                                Image(systemName: "chevron.right").font(.caption)
                            }
                            .padding(7).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.modifier(EngineeringReadListScroll())
            }
        }
    }

    private func previewPanel(_ preview: EngineeringReadPreview) -> some View {
        DashboardCard(tint: Theme.signal) {
            HStack {
                Text(verbatim: preview.entry.relativePath).font(.headline)
                Spacer()
                Button("Закрыть текст") { session.clearPreview() }
            }
            Text("Локальная временная копия · \(preview.entry.byteCount) Б · без сохранения")
                .font(.caption).foregroundStyle(Theme.secondary)
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: preview.text.isEmpty ? "(пустой файл)" : preview.text)
                    .font(.system(.body, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
            }.frame(minHeight: 90, maxHeight: 420)
        }
    }
    private func revoke() {
        session.revoke()
        filter = ""
        issue = nil
        pickerProject = nil; pickerProfile = nil
    }
    private func message(_ error: Error) -> String {
        switch error as? EngineeringReadIssue {
        case .unsafeRoot: "Небезопасная или слишком широкая папка, путь со ссылкой либо недоступным предком. Выбери непосредственно каталог проекта."
        case .unsafePath, .denied: "Доступ к этому имени или действию не разрешён."
        case .staleSelection: "Снимок или выбор проекта устарел. Обнови список."
        case .changed: "Файл изменился после получения списка или заменён. Текст не прочитан; обнови список."
        case .tooLarge: "Файл превысил ограничение безопасного просмотра."
        case .unsupportedText: "Содержимое не является допустимым текстом UTF-8."
        case .sensitiveText: "В тексте обнаружены признаки конфиденциальных данных. Предпросмотр заблокирован."
        default: "Файл или папка недоступны. Содержимое не сохранено."
        }
    }
}

/// Keep long metadata lists usable within the larger dashboard.
private struct EngineeringReadListScroll: ViewModifier {
    func body(content: Content) -> some View { ScrollView { content }.frame(maxHeight: 420) }
}
