import SwiftUI
import MainCore

/// Owner-entered public repository only. No account login, code/content
/// downloads, background refresh, model calls or GitHub mutations.
@MainActor struct GitHubObservationView: View {
    let space: Workspace
    let confidential: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var input = ""
    @State private var inspector = GitHubPublicInspector()
    @State private var snapshot: GitHubPublicSnapshot?
    @State private var page: GitHubObservationPage?
    @State private var task: Task<Void, Never>?
    @State private var operation = UUID()
    @State private var notice: String?
    @State private var busy = false
    private var allowed: Bool {
        scenePhase == .active && space.githubObservationAvailable(confidential: confidential)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                DashboardTitle(title: "GitHub · публичный репозиторий",
                    subtitle: "Ручной обзор последних issues и pull requests. Без ключей, аккаунта и изменений.",
                    icon: "chevron.left.forwardslash.chevron.right", tint: Theme.signal)
                DashboardCard {
                    Text("После нажатия «Получить» имя введённого репозитория отправится только на официальный api.github.com (до трёх GET-запросов). Ничего не отправляется моделям.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                    HStack {
                        TextField("owner/repository", text: $input).disabled(busy || !allowed)
                        Button("Получить") { fetch() }.buttonStyle(.borderedProminent)
                            .disabled(busy || !allowed || GitHubPublicRepository(input) == nil)
                        if busy { Button("Отмена") { cancel(clear: false) } }
                    }
                    if let until = inspector.blockedUntil, until > Date() {
                        Text("Ограничение GitHub до " + until.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(Theme.warning)
                    }
                }
                if let snapshot, allowed {
                    summary(snapshot)
                    observation(snapshot)
                    latest(snapshot)
                } else {
                    DashboardEmpty(title: "Снимок не загружен",
                        subtitle: "Введите имя публичного репозитория. Закрытые репозитории и пользовательские API-ключи не поддерживаются.",
                        icon: "tray")
                }
                if allowed {
                    Button("Очистить сохранённое наблюдение GitHub") {
                        run {
                            try await space.disableGitHubObservation(confidential: confidential)
                            if let snapshot { try await loadObservation(snapshot) }
                            notice = "Локальный журнал GitHub очищен."
                        }
                    }.disabled(busy)
                }
                if let notice { Text(notice).font(.caption).foregroundStyle(Theme.secondary) }
                if busy { ProgressView().controlSize(.small) }
            }
            .padding(24).frame(maxWidth: 850, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .onChange(of: input) { cancel(clear: true) }
        .onChange(of: space.navigationIdentity) { cancel(clear: true) }
        .onChange(of: space.generation) { cancel(clear: true) }
        .onChange(of: allowed) { if !allowed { cancel(clear: true) } }
        .onDisappear { cancel(clear: true) }
    }

    private func summary(_ snapshot: GitHubPublicSnapshot) -> some View {
        DashboardCard(tint: Theme.signal) {
            HStack {
                Text(verbatim: snapshot.repository.fullName).font(.title2.bold())
                Spacer()
                DashboardTag(title: snapshot.archived ? "Архив" : "Публичный", icon: "lock.open")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 135))]) {
                DashboardMetric(title: "Звёзды", value: String(snapshot.stars), icon: "star")
                DashboardMetric(title: "Открытые issues + PR", value: String(snapshot.openIssueAndPRCount), icon: "number")
            }
            Text("Снимок: " + snapshot.fetched.formatted(date: .abbreviated, time: .shortened))
                .font(.caption).foregroundStyle(Theme.secondary)
            if let pushed = snapshot.pushedAt {
                Text("Последний push: " + pushed.formatted(date: .abbreviated, time: .shortened)).font(.caption)
            }
        }
    }

    private func observation(_ snapshot: GitHubPublicSnapshot) -> some View {
        DashboardCard(tint: Theme.accent) {
            Text("Локальное наблюдение").font(.headline)
            Text("Отдельное разрешение: в зашифрованном журнале только непрозрачные идентификаторы и типы событий. Заголовки, авторы, номера issues/PR и имя репозитория не сохраняются.")
                .font(.caption).foregroundStyle(Theme.secondary)
            if let page {
                if page.status.health == .disabled {
                    Button("Разрешить для этого репозитория") {
                        run {
                            try await space.enableGitHubObservation(snapshot, confidential: confidential)
                            try await loadObservation(snapshot)
                        }
                    }.disabled(busy || !snapshot.fresh(now: .now))
                    Text("Новое разрешение заменяет ранее выбранный репозиторий.").font(.caption2)
                } else {
                    Button("Обработать уже загруженный снимок") {
                        run {
                            let receipt = try await space.refreshGitHubObservation(snapshot, confidential: confidential)
                            try await loadObservation(snapshot)
                            notice = "Новых: \(receipt.accepted), без изменений: \(receipt.duplicates). Сетевых запросов нет."
                        }
                    }.buttonStyle(.borderedProminent).disabled(busy || !snapshot.fresh(now: .now))
                    Text("Непросмотрено: \(page.pending.count) · значимых групп: \(page.attention.groups.filter { $0.level != .routine }.count)")
                        .font(.caption)
                    if !page.pending.isEmpty {
                        Button("Отметить видимую часть просмотренной") {
                            run {
                                try await space.acknowledgeGitHubObservation(Set(page.pending.map { $0.event.id }),
                                    page: page, snapshot: snapshot, confidential: confidential)
                                try await loadObservation(snapshot)
                            }
                        }.disabled(busy || !snapshot.fresh(now: .now))
                    }
                }
            }
            Text("Снимок действителен для обработки 5 минут; затем вручную нажмите «Получить». Не полный журнал GitHub и не синхронизация.")
                .font(.caption2).foregroundStyle(Theme.secondary)
        }
    }

    private func latest(_ snapshot: GitHubPublicSnapshot) -> some View {
        DashboardCard {
            Text("Последние обновления · \(snapshot.rows.count)").font(.headline)
            Text(snapshot.hasIssues ? "До 20 строк issues (PR из них исключены) и до 20 pull requests." :
                    "Issues отключены; показана до 20 строк pull requests.").font(.caption).foregroundStyle(Theme.secondary)
            if snapshot.partial {
                Text("Частичные страницы; отсутствие записи не означает закрытие, удаление или слияние.").font(.caption).foregroundStyle(Theme.warning)
            }
            ForEach(snapshot.rows) { row in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        DashboardTag(title: row.kind == .issue ? "Issue" : "PR", tint: Theme.signal)
                        Text("#\(row.number)").font(.caption.monospacedDigit())
                        Spacer()
                        DashboardTag(title: row.state == .open ? (row.draft == true ? "Черновик" : "Открыто") : "Закрыто",
                                     tint: row.state == .open ? Theme.accent : Theme.secondary)
                    }
                    Text(verbatim: row.title).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Text(row.updatedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2).foregroundStyle(Theme.secondary)
                    Divider()
                }
            }
        }
    }

    private func fetch() {
        guard let repo = GitHubPublicRepository(input), allowed else { return }
        snapshot = nil; page = nil
        run {
            let value = try await inspector.inspect(repo)
            try Task.checkCancellation()
            guard allowed, GitHubPublicRepository(input) == repo else { return }
            snapshot = value
            try await loadObservation(value)
            notice = "Получен ограниченный публичный снимок. Внешних изменений нет."
        }
    }
    private func loadObservation(_ snapshot: GitHubPublicSnapshot) async throws {
        let result = try await space.githubObservationPage(snapshot, confidential: confidential)
        try Task.checkCancellation()
        guard allowed, self.snapshot == snapshot else { return }
        page = result
    }
    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy, allowed else { return }
        let id = UUID(); operation = id; busy = true; notice = nil
        task = Task { @MainActor in
            defer { if operation == id { busy = false; task = nil } }
            do { try await action() }
            catch is CancellationError {}
            catch {
                guard operation == id, !Task.isCancelled else { return }
                notice = (error as? GitHubInspectorIssue)?.errorDescription ??
                    "Снимок или локальное разрешение недоступны. Автоматического повтора нет."
            }
        }
    }
    private func cancel(clear: Bool) {
        operation = UUID(); task?.cancel(); task = nil; busy = false
        if clear { snapshot = nil; page = nil; notice = nil }
    }
}
