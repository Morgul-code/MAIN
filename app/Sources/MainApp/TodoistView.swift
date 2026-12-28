import SwiftUI
import MainCore
import MainDomain

struct TodoistView: View {
    let main: Client
    let space: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var useSavedKey = false
    @State private var saveKey = false
    @State private var loading = false
    @State private var snapshot: TodoistSnapshot?
    @State private var observationLease: TodoistObservationLease?
    @State private var pendingObservationBinding: String?
    @State private var loadRun = UUID()
    @State private var selected = Set<String>()
    @State private var notice: String?
    @State private var task: Task<Void, Never>?
    @State private var savedAccessNeeded = false
    @State private var savedKeyAvailable = false
    @State private var writeAllowed = false
    @State private var pendingWrite = false
    @State private var confirmingResolution = false
    private var vault: TodoistKeychain { TodoistKeychain(namespace: main.profileNamespace) }

    private struct SelectionKey: Equatable {
        let fieldBinding: String?
        let empty: Bool
        let saved: Bool
        let saveChoice: Bool
    }
    private var selectionKey: SelectionKey {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return .init(fieldBinding: trimmed.isEmpty ? nil : AgentServiceBinding.todoist(trimmed, profile: main.profileNamespace.scope),
                     empty: trimmed.isEmpty, saved: useSavedKey, saveChoice: saveKey)
    }
    private struct AuthorityKey: Equatable {
        let profile: UUID
        let workspace: UUID?
        let namespace: String
        let confidential: Bool
        let lab: Bool
        let mode: String
        let grants: [AgentServiceStoredGrant]
    }
    private var authorityKey: AuthorityKey {
        .init(profile: space.navigationIdentity, workspace: main.workspace?.navigationIdentity,
              namespace: main.profileNamespace.scope, confidential: main.confidential, lab: main.inLab,
              mode: main.mode.rawValue, grants: space.agentServiceReadGrants)
    }


    /// Only the exact digest from the successful, user-initiated read is
    /// eligible. A manually typed credential must still match its field;
    /// saved-key mode refers only to the token read during that fetch, not
    /// a subsequent Keychain lookup. No token is kept in this lease.
    private var matchingLease: TodoistObservationLease? {
        guard let lease = observationLease, let snapshot, main.workspace === space,
              !main.inLab, !main.confidential else { return nil }
        let selection = selectionKey
        guard lease.matches(profile: space.navigationIdentity, namespace: main.profileNamespace.scope,
                            usesSavedKey: selection.saved, saveChoice: selection.saveChoice, fetched: snapshot.fetched,
                            fieldBinding: selection.fieldBinding, fieldEmpty: selection.empty) else { return nil }
        return lease
    }

    @ViewBuilder private var observationPanel: some View {
        if main.workspace === space, !main.inLab, !main.confidential,
           main.mode != .demo, !space.networked {
            ObservationCachePanel(source: .todoist, space: space, binding: matchingLease?.binding ?? (loading ? pendingObservationBinding : nil),
                cache: matchingLease != nil ? snapshot.map(ObservationCache.todoist) : nil,
                confidential: main.confidential, manualLoadInProgress: loading).disabled(loading || main.locked)
        }
    }

    private func invalidateReadCache() {
        loadRun = UUID(); task?.cancel(); task = nil; loading = false
        snapshot = nil; observationLease = nil; pendingObservationBinding = nil; selected.removeAll()
    }
    private func selectionChanged() {
        // Programmatic switch to the exact token just saved within the
        // successful read is verified by its newly installed lease; any
        // other token/mode/save change invalidates both snapshot and lease.
        if matchingLease == nil { invalidateReadCache() }
    }


    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Todoist · просроченные и сегодня").font(.title2.bold())
                    Text("Чтение, локальные копии и создание новых задач по команде.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).accessibilityLabel("Закрыть").keyboardShortcut(.cancelAction)
            }
            Text("Личный API-токен даёт полный доступ к аккаунту. MAIN обращается только к api.todoist.com. Токен и полученные задачи не отправляются внешним моделям.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                SecureField("API-токен · только на Mac", text: $key).disabled(useSavedKey || loading)
                Link("Где найти токен", destination: URL(string: "https://www.todoist.com/help/todoist/integrations/find-your-api-token-Jpzx9IIlB")!)
            }
            HStack {
                Toggle("Использовать сохранённый ключ", isOn: $useSavedKey).disabled(loading)
                Toggle("Сохранить в Связке ключей", isOn: $saveKey).disabled(useSavedKey || loading)
            }.font(.callout)
            if savedAccessNeeded {
                Button("Разрешить доступ к сохранённому ключу") {
                    refreshWriteStatus(mode: .interactive)
                    useSavedKey = savedKeyAvailable
                }.buttonStyle(PlanActionStyle()).disabled(loading || main.locked || main.inLab || main.confidential)
            }
            HStack {
                Button("Обновить список") { load() }.buttonStyle(.borderedProminent)
                    .disabled(loading || main.locked || (!useSavedKey && key.isEmpty) || main.inLab || main.confidential)
                Button("Удалить сохранённый ключ") {
                    guard main.workspace === space, !main.inLab, !main.confidential else { return }
                    do { try vault.erase(); invalidateReadCache(); useSavedKey = false; key = ""; refreshWriteStatus(); notice = "Локальный ключ удалён." }
                    catch { notice = "Не удалось удалить ключ." }
                }.disabled(loading || main.locked)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                if let snapshot { Text(snapshot.fetched, style: .time).font(.caption) }
            }
            writeControls
            observationPanel
            if let snapshot, matchingLease != nil {
                let eligible = snapshot.tasks.filter(\.safeToCopy)
                let overdue = snapshot.tasks.filter(\.overdue).count
                Text("Просрочено: \(overdue) · Сегодня: \(snapshot.tasks.count - overdue)")
                    .font(.headline)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(snapshot.tasks) { item in
                            HStack(alignment: .top, spacing: 12) {
                                Toggle(isOn: Binding(get: { selected.contains(item.id) }, set: {
                                    if $0 { selected.insert(item.id) } else { selected.remove(item.id) }
                                })) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: item.title).fixedSize(horizontal: false, vertical: true)
                                        Text(item.overdue ? "Просрочено" : "Сегодня").font(.caption)
                                            .foregroundStyle(item.overdue ? Color.orange : Color.secondary)
                                        Text("P\(5 - item.priority)" + (item.recurring ? " · повторяется (только просмотр)" : ""))
                                            .font(.caption).foregroundStyle(.secondary)
                                        if let date = item.due {
                                            Text(verbatim: "Дата Todoist: " + date).font(.caption).foregroundStyle(.secondary)
                                        }
                                        if let date = item.deadline {
                                            Text(verbatim: "Крайний срок: " + date).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }.toggleStyle(.checkbox).disabled(!item.safeToCopy)
                            }
                            Divider()
                        }
                        if snapshot.tasks.isEmpty { Text("У Todoist нет просроченных задач и задач на сегодня.") }
                    }
                }
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Копии только на Mac. Повторы не добавляются.")
                        Text("Недоступны для копирования: \(snapshot.tasks.count - eligible.count)")
                    }.font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Добавить выбранные (\(selected.count))") { copy(snapshot?.tasks.filter { selected.contains($0.id) } ?? []) }
                        .buttonStyle(.bordered).disabled(selected.isEmpty || copyingBlocked)
                    Button("Добавить все в MAIN (\(eligible.count))") { copy(eligible) }
                        .buttonStyle(.borderedProminent).disabled(eligible.isEmpty || copyingBlocked)
                        .accessibilityLabel("Добавить все доступные задачи только на Mac")
                }
            } else {
                Spacer()
                Text("Никакие данные не запрашиваются до нажатия «Обновить список».")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let notice { Text(verbatim: notice).font(.callout).foregroundStyle(.secondary) }
        }
        .padding(24).frame(minWidth: 680, idealWidth: 760, minHeight: 540)
        .onAppear { refreshWriteStatus(); useSavedKey = savedKeyAvailable }
        .onChange(of: selectionKey) {
            if useSavedKey && !key.isEmpty { key = "" }
            selectionChanged()
        }
        .onChange(of: authorityKey) { invalidateReadCache() }
        .onDisappear { invalidateReadCache(); key = "" }
    }

    private var copyingBlocked: Bool {
        main.locked || main.inLab || main.confidential || main.workspace !== space || loading || space.networked || matchingLease == nil
    }

    private func copy(_ rows: [TodoistTask]) {
        guard !copyingBlocked, !rows.isEmpty else { return }
        do {
            let report = try space.copyTodoistTasks(rows)
            notice = "Скопировано: \(report.saved). Повторы: \(report.duplicates). Todoist не изменён."
            selected.removeAll()
        } catch { notice = Client.describe(error) }
    }

    private var writeControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Разрешить создание задач в Todoist из чата", isOn: Binding(get: { writeAllowed }, set: { allowed in
                guard !main.locked, !loading, !main.inLab, !main.confidential, main.workspace === space else { return }
                do {
                    try vault.setTaskCreationAllowed(allowed)
                    refreshWriteStatus()
                    notice = allowed ? "Создание задач разрешено только по явной команде." : "Создание задач отключено."
                } catch { notice = "Сначала сохраните действительный ключ Todoist."; refreshWriteStatus() }
            })).disabled(!savedKeyAvailable || loading || main.locked || main.confidential || main.inLab)
            Text("Используется сохранённый ключ. Явная команда «Добавь задачу в Todoist: подготовить доклад» отправит только название во «Входящие». Без дат, изменений, удаления, фоновых действий или повторов. Модель не участвует.")
                .font(.caption).foregroundStyle(.secondary)
            if pendingWrite {
                HStack {
                    Text("Предыдущий запрос требует ручной проверки.").foregroundStyle(Theme.warning)
                    Spacer()
                    Button("Я проверил Todoist…") { confirmingResolution = true }
                        .disabled(main.locked || loading || main.inLab || main.confidential)
                        .confirmationDialog("Вы уже проверили «Входящие» в Todoist?", isPresented: $confirmingResolution, titleVisibility: .visible) {
                            Button("Проверил · снять блокировку") {
                                guard !main.locked, !loading, !main.inLab, !main.confidential, main.workspace === space else { return }
                                do {
                                    try vault.resolvePendingTaskCreation()
                                    refreshWriteStatus()
                                    notice = "Блокировка снята. Ни один запрос не повторён."
                                } catch { notice = "Не удалось снять блокировку." }
                            }
                            Button("Отмена", role: .cancel) {}
                        } message: {
                            Text("Если предыдущая задача создана, не отправляйте ту же команду снова. MAIN не будет повторять запрос автоматически.")
                        }

                }.font(.caption)
            }
        }
        .padding(10).background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
    }

    private func refreshWriteStatus(mode: KeychainReadMode = .silent) {
        guard main.workspace === space, !main.inLab, !main.confidential else { return }
        do {
            let status = try vault.status(mode: mode)
            savedKeyAvailable = status.saved
            writeAllowed = status.allowsCreate
            pendingWrite = status.pending
            savedAccessNeeded = false
        } catch {
            savedKeyAvailable = false
            writeAllowed = false
            pendingWrite = false
            savedAccessNeeded = true
            notice = "Состояние сохранённого ключа не проверено. Разрешите доступ вручную."
        }
    }

    private func load() {
        guard !loading, !main.locked, !main.inLab, !main.confidential, main.workspace === space else { return }
        let token: String
        do {
            if useSavedKey {
                guard let stored = try vault.load() else { notice = "Сохранённого ключа нет."; return }
                token = stored
            } else { token = key.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard TodoistReader.validToken(token) else { notice = TodoistIssue.token.errorDescription; return }
        } catch { notice = "Связка ключей недоступна."; return }
        let shouldSave = saveKey && !useSavedKey
        let namespace = main.profileNamespace.scope, profile = space.navigationIdentity
        let authority = authorityKey
        let initialSaved = useSavedKey, initialSaveChoice = saveKey
        let binding = AgentServiceBinding.todoist(token, profile: namespace)
        let id = UUID(); loadRun = id
        loading = true; pendingObservationBinding = binding
        selected.removeAll(); snapshot = nil; observationLease = nil; notice = nil
        task = Task {
            defer { if loadRun == id { loading = false; task = nil; pendingObservationBinding = nil } }
            do {
                let found = try await TodoistReader().todayAndOverdue(token: token)
                try Task.checkCancellation()
                guard loadRun == id, main.workspace === space, !main.inLab, !main.confidential,
                      main.profileNamespace.scope == namespace, space.navigationIdentity == profile,
                      authorityKey == authority, useSavedKey == initialSaved, saveKey == initialSaveChoice
                else { return }
                if !initialSaved {
                    guard AgentServiceBinding.todoist(key.trimmingCharacters(in: .whitespacesAndNewlines),
                                                      profile: namespace) == binding else { return }
                }
                if shouldSave {
                    // Same token from this explicit fetch; switching to saved
                    // mode does not imply a different connection.
                    do { try vault.save(token); useSavedKey = true; key = ""; refreshWriteStatus() }
                    catch { notice = "Список получен, но ключ не сохранён." }
                }
                if let binding {
                    observationLease = TodoistObservationLease(binding: binding, profile: profile, namespace: namespace,
                        usesSavedKey: useSavedKey, saveChoice: saveKey, fetched: found.fetched)
                    snapshot = found
                }
            } catch is CancellationError {} catch {
                if loadRun == id && !Task.isCancelled {
                    notice = (error as? TodoistIssue)?.errorDescription ?? "Не удалось загрузить Todoist."
                }
            }
        }
    }
}
