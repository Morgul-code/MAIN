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
    @State private var selected = Set<String>()
    @State private var notice: String?
    @State private var task: Task<Void, Never>?
    @State private var confirming = false
    private var vault: TodoistKeychain { TodoistKeychain(namespace: main.profileNamespace) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Todoist · просроченные и сегодня").font(.title2.bold())
                    Text("Реальное чтение. MAIN не изменяет задачи в Todoist.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).accessibilityLabel("Закрыть").keyboardShortcut(.cancelAction)
            }
            Text("Личный API-токен даёт полный доступ к аккаунту. MAIN использует только чтение на api.todoist.com; токен и задачи не отправляются моделям.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                SecureField("API-токен · только на Mac", text: $key).disabled(useSavedKey || loading)
                Link("Где найти токен", destination: URL(string: "https://www.todoist.com/help/todoist/integrations/find-your-api-token-Jpzx9IIlB")!)
            }
            HStack {
                Toggle("Использовать сохранённый ключ", isOn: $useSavedKey).disabled(loading)
                Toggle("Сохранить в Связке ключей", isOn: $saveKey).disabled(useSavedKey || loading)
            }.font(.callout)
            HStack {
                Button("Обновить список") { load() }.buttonStyle(.borderedProminent)
                    .disabled(loading || (!useSavedKey && key.isEmpty) || main.inLab || main.confidential)
                Button("Удалить сохранённый ключ") {
                    do { try vault.erase(); useSavedKey = false; key = ""; notice = "Локальный ключ удалён." }
                    catch { notice = "Не удалось удалить ключ." }
                }.disabled(loading)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                if let snapshot { Text(snapshot.fetched, style: .time).font(.caption) }
            }
            if let snapshot {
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
                    Text("Копии независимы от Todoist. Повторы не добавляются.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Копировать в MAIN (\(selected.count))") { confirming = true }
                        .buttonStyle(.borderedProminent).disabled(selected.isEmpty || selected.count > 200 || loading || space.busy || space.networked)
                }
            } else {
                Spacer()
                Text("Никакие данные не запрашиваются до нажатия «Обновить список».")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let notice { Text(verbatim: notice).font(.callout).foregroundStyle(.secondary) }
        }
        .padding(24).frame(minWidth: 680, idealWidth: 760, minHeight: 540)
        .onDisappear { task?.cancel(); task = nil; key = ""; snapshot = nil; selected.removeAll() }
        .confirmationDialog("Создать локальные копии \(selected.count) задач?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Копировать только на Mac") {
                do {
                    let report = try space.copyTodoistTasks(snapshot?.tasks.filter { selected.contains($0.id) } ?? [])
                    notice = "Скопировано: \(report.saved). Повторы: \(report.duplicates). Todoist не изменён."
                    selected.removeAll()
                } catch { notice = Client.describe(error) }
            }
            Button("Отмена", role: .cancel) {}
        }
    }

    private func load() {
        guard !loading, !main.inLab, !main.confidential else { return }
        let token: String
        do {
            if useSavedKey {
                guard let stored = try vault.load() else { notice = "Сохранённого ключа нет."; return }
                token = stored
            } else { token = key.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard TodoistReader.validToken(token) else { notice = TodoistIssue.token.errorDescription; return }
        } catch { notice = "Связка ключей недоступна."; return }
        let shouldSave = saveKey && !useSavedKey
        loading = true
        selected.removeAll()
        snapshot = nil
        notice = nil
        task = Task {
            defer { loading = false }
            do {
                let found = try await TodoistReader().todayAndOverdue(token: token)
                try Task.checkCancellation()
                snapshot = found
                if shouldSave {
                    do { try vault.save(token); useSavedKey = true; key = "" }
                    catch { notice = "Список получен, но ключ не сохранён." }
                }
            } catch is CancellationError {} catch {
                notice = (error as? TodoistIssue)?.errorDescription ?? "Не удалось загрузить Todoist."
            }
        }
    }
}
