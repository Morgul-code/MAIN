import SwiftUI
import MainCore
import MainDomain

/// Explicitly opened dashboard. Optional local task cadence runs ONLY while
/// this scene is active. No external polling, models, or background jobs.
struct ObservationDashboardView: View {
    let space: Workspace
    let confidential: Bool
    var openTasks: () -> Void = {}

    @State private var page: LocalObservationPage?
    @State private var cacheOverview: [ObservationCacheOverview] = []
    @State private var working = false
    @State private var issue: String?
    @State private var report: String?
    @State private var showPending = false
    @State private var workActivityOpen = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var cadence = ForegroundObservationSchedule()
    @State private var clockOrigin = ContinuousClock().now
    @State private var scheduledProfile: UUID?
    @State private var scheduledGrants: Grants?
    @State private var scheduledTask: Task<Void, Never>?
    private var automaticRunning: Bool { cadence.health == .running }
    private var elapsed: TimeInterval {
        let c = clockOrigin.duration(to: ContinuousClock().now).components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
    private var automaticAuthorized: Bool {
        scenePhase == .active && !confidential && space.localObservationAvailable &&
            scheduledProfile == space.navigationIdentity && scheduledGrants == space.grants
    }


    private struct Key: Hashable {
        let profile: UUID
        let generation: Int
        let confidential: Bool
        let available: Bool
    }
    private var key: Key {
        .init(profile: space.navigationIdentity, generation: space.generation,
              confidential: confidential, available: space.localObservationAvailable)
    }
    private var current: LocalObservationPage? {
        guard let page, space.localObservationCurrent(page, confidential: confidential) else { return nil }
        return page
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                DashboardTitle(title: "Наблюдение",
                    subtitle: "События → внимание → анализ → решение. Локальная проверка без моделей.",
                    icon: "waveform.path.ecg", tint: Theme.signal)
                DashboardTag(title: "Без сети · 0 вызовов моделей", icon: "lock.shield")
                if confidential || space.networked {
                    DashboardEmpty(title: "Наблюдение недоступно",
                        subtitle: "Откройте обычный локальный профиль MAIN. В конфиденциальном или удалённом режиме данные не читаются.", icon: "lock")
                } else if let page = current {
                    source(page)
                    if page.status.health != .disabled { automaticControls }
                    if page.status.health != .disabled && space.localObservationAvailable {
                        metrics(page)
                        attention(page)
                        pending(page)
                    }
                    DomainObservationsSection(space: space, confidential: confidential)
                    DialogueObservationSection(space: space, confidential: confidential)
                    ManualObservationImportSection(space: space, confidential: confidential)
                    futureSources
                } else {
                    if issue == nil { ProgressView("Открываем локальный журнал…") }
                    Button("Повторить") { launch { try await reload() } }
                        .disabled(working || automaticRunning)
                }
                if let issue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.warning).font(.callout)
                }
                if let report { Text(report).font(.caption).foregroundStyle(Theme.secondary) }
                if working || automaticRunning { ProgressView().controlSize(.small) }
            }
            .padding(24).frame(maxWidth: 850, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .task(id: key) {
            page = nil; cacheOverview = []; report = nil; issue = nil
            if !confidential && !space.networked {
                do { try await reload() }
                catch { if !Task.isCancelled { issue = message(error) } }
            }
        }
        .onChange(of: space.generation) {
            guard cadence.enabled else { return }
            guard automaticAuthorized else { stopAutomatic(); return }
            cadence.changed(at: elapsed)
            armAutomatic()
        }
        .onChange(of: space.grants) { if cadence.enabled { stopAutomatic() } }
        .onChange(of: space.navigationIdentity) { stopAutomatic() }
        .onChange(of: confidential) { if confidential { stopAutomatic() } }
        .onChange(of: scenePhase) { if scenePhase != .active { stopAutomatic() } }
        .onChange(of: space.localObservationAvailable) { if !space.localObservationAvailable { stopAutomatic() } }
        .onDisappear { stopAutomatic() }
        .sheet(isPresented: $workActivityOpen) {
            VStack(alignment: .leading) {
                HStack {
                    Spacer()
                    Button("Готово") { workActivityOpen = false }.keyboardShortcut(.cancelAction)
                }.padding()
                MacActivityObservationView(space: space, confidential: confidential)
            }.frame(width: 720, height: 600).background(Theme.background)
        }
    }

    private var automaticControls: some View {
        DashboardCard(tint: Theme.signal) {
            HStack {
                Label("Автопроверка задач", systemImage: "timer").font(.headline)
                Spacer()
                if cadence.enabled {
                    Button("Остановить") { stopAutomatic() }.buttonStyle(.bordered)
                } else {
                    Button("Включить на время просмотра") { startAutomatic() }
                        .buttonStyle(.bordered)
                        .disabled(working || scenePhase != .active || !space.localObservationAvailable)
                }
            }
            Text("Только этот открытый активный экран. Проверка не чаще раза в 30 секунд, обычно раз в 5 минут; изменения собираются вместе. Не более 12 проверок за включение. Закрытие окна, уход приложения в фон или изменение прав останавливает режим.")
                .font(.caption).foregroundStyle(Theme.secondary)
            switch cadence.health {
            case .disabled: Text("Выключено · ручная проверка доступна").font(.caption)
            case .waiting:
                if let due = cadence.nextDue {
                    Text("Ожидает · не раньше " + Date().addingTimeInterval(max(0, due - elapsed)).formatted(date: .omitted, time: .shortened))
                        .font(.caption)
                }
            case .running: Text("Проверяется локальный снимок…").font(.caption)
            case .failed: Text("Остановлено после ошибки. Автоматического повтора нет.").font(.caption).foregroundStyle(Theme.warning)
            case .exhausted: Text("Лимит этой сессии исчерпан. Можно вручную включить новую сессию.").font(.caption)
            }
            if cadence.health != .disabled {
                Text("Попытки: \(cadence.attempts) / \(ForegroundObservationSchedule.attemptLimit) · 0 токенов")
                    .font(.caption2).foregroundStyle(Theme.secondary)
            }
        }
    }

    @MainActor private func startAutomatic() {
        guard let current, current.status.health != .disabled, !working,
              scenePhase == .active, !confidential, space.localObservationAvailable else { return }
        scheduledProfile = space.navigationIdentity; scheduledGrants = space.grants
        cadence.start(at: elapsed)
        issue = nil; report = nil
        armAutomatic()
    }

    @MainActor private func stopAutomatic() {
        scheduledTask?.cancel(); scheduledTask = nil
        scheduledProfile = nil; scheduledGrants = nil
        cadence.stop()
    }

    /// One cancellable sleep, no polling loop. Change events rearm the sleep;
    /// each successful attempt rearms the next due check. A failed operation
    /// stops the session, a stale task cannot resurrect a disabled scheduler.
    @MainActor private func armAutomatic() {
        guard cadence.health == .waiting, let due = cadence.nextDue else { return }
        guard automaticAuthorized else { stopAutomatic(); return }
        scheduledTask?.cancel()
        let delay = max(0, due - elapsed)
        scheduledTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(delay)); try Task.checkCancellation() }
            catch { return }
            guard automaticAuthorized, !working else { stopAutomatic(); return }
            guard let ticket = cadence.begin(at: elapsed) else {
                scheduledTask = nil
                armAutomatic()
                return
            }
            do {
                let receipt = try await space.refreshLocalObservation(confidential: confidential)
                try Task.checkCancellation()
                guard automaticAuthorized else { stopAutomatic(); return }
                try await reload()
                try Task.checkCancellation()
                guard automaticAuthorized else { stopAutomatic(); return }
                guard cadence.finish(ticket, at: elapsed, success: true) else { return }
                report = "Автопроверка: новых \(receipt.accepted), без изменений \(receipt.duplicates)"
                scheduledTask = nil
                armAutomatic()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, cadence.finish(ticket, at: elapsed, success: false) else { return }
                issue = message(error); scheduledTask = nil
            }
        }
    }

    private func source(_ page: LocalObservationPage) -> some View {
        DashboardCard(tint: Theme.signal, emphasized: true) {
            HStack {
                Label("Задачи и план MAIN", systemImage: "checklist").font(.headline)
                Spacer()
                DashboardTag(title: status(page), tint: page.status.health == .disabled ? Theme.secondary : Theme.accent)
            }
            Text("При разрешении читаются только подтверждённые доступные задачи: сроки, приоритеты, время блоков и дороги. Текст задач в журнал не записывается.")
                .font(.callout).foregroundStyle(Theme.secondary)
            if let date = page.status.lastAttempt {
                Text("Последнее обновление: " + date.formatted(date: .abbreviated, time: .shortened)).font(.caption)
            }
            HStack {
                if page.status.health == .disabled {
                    Button("Разрешить наблюдение") {
                        launch { try await space.enableLocalObservation(confidential: confidential); try await reload() }
                    }.buttonStyle(.borderedProminent).disabled(working || automaticRunning || !space.localObservationAvailable)
                } else {
                    Button("Обновить вручную") {
                        launch {
                            let receipt = try await space.refreshLocalObservation(confidential: confidential)
                            try await reload()
                            report = "Новых: \(receipt.accepted) · без изменений: \(receipt.duplicates)"
                        }
                    }.buttonStyle(.borderedProminent).disabled(working || automaticRunning || !space.localObservationAvailable)
                    Button("Отключить и очистить") {
                        launch { try await space.disableLocalObservation(confidential: confidential); try await reload() }
                    }.disabled(working || automaticRunning)
                }
                Spacer()
                Button("Открыть задачи", action: openTasks)
            }
            if !space.localObservationAvailable {
                Text("Задачи недоступны по текущим полномочиям или выполняется другая операция.")
                    .font(.caption).foregroundStyle(Theme.warning)
            }
        }
    }
    private func status(_ page: LocalObservationPage) -> String {
        switch page.status.health {
        case .disabled: "Выключено"
        case .idle: "Разрешено, ожидает обновления"
        case .ready: "Снимок получен"
        case .failed: "Ошибка чтения"
        }
    }
    private func metrics(_ page: LocalObservationPage) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 9)]) {
            DashboardMetric(title: "Не просмотрено", value: String(page.pending.count), icon: "tray")
            DashboardMetric(title: "Срочные группы",
                value: String(page.attention.groups.filter { $0.level == .urgent }.count),
                icon: "bolt.circle", tint: Theme.warning)
            DashboardMetric(title: "Записей в снимке", value: String(page.entries.count), icon: "list.bullet.rectangle")
        }
    }
    private func attention(_ page: LocalObservationPage) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Требуют внимания").font(.headline)
            let flagged = page.attention.groups.filter { $0.level != .routine }
            if flagged.isEmpty {
                DashboardEmpty(title: "Нет непросмотренных сигналов",
                    subtitle: "Это касается последнего локального снимка, а не всего расписания.", icon: "checkmark.circle")
            }
            ForEach(Array(flagged.prefix(20).enumerated()), id: \.offset) { _, group in
                DashboardCard(tint: group.level == .urgent ? Theme.warning : Theme.signal) {
                    DashboardTag(title: group.level == .urgent ? "Срочно" : "Проверить",
                        tint: group.level == .urgent ? Theme.warning : Theme.signal)
                    Text(group.reasons.map(reason).joined(separator: " · ")).font(.callout.weight(.medium))
                    Text("\(group.eventIDs.count) связанных событий · " +
                         (group.needsThought ? "кандидат для анализа; модель не вызывалась" : "правило без модели"))
                        .font(.caption).foregroundStyle(Theme.secondary)
                    Button("Отметить просмотренным") {
                        acknowledge(Set(group.eventIDs).intersection(Set(page.pending.map { $0.event.id })), page: page)
                    }.disabled(working || automaticRunning)
                }
            }
            if flagged.count > 20 { Text("Показано 20 из \(flagged.count) групп; весь список доступен через события.").font(.caption) }
        }
    }
    private func pending(_ page: LocalObservationPage) -> some View {
        DisclosureGroup(isExpanded: $showPending) {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(page.pending, id: \.event.id) { row in
                    DashboardCard {
                        Text(row.event.kind == .appointment ? "Блок плана" : "Задача").font(.callout.weight(.medium))
                        if let date = row.event.dueAt { Text("Срок: " + date.formatted()).font(.caption) }
                        if let start = row.event.startsAt, let end = row.event.endsAt {
                            Text(start.formatted() + " — " + end.formatted()).font(.caption)
                        }
                        Text("Событие #" + String(row.event.id.uuidString.prefix(8))).font(.caption2).foregroundStyle(Theme.secondary)
                        Button("Просмотрено") { acknowledge([row.event.id], page: page) }.disabled(working || automaticRunning)
                    }
                }
            }.padding(.top, 8)
        } label: { Text("События · \(page.pending.count)").font(.headline) }
    }
    private var futureSources: some View {
        DashboardCard {
            Text("Другие источники").font(.headline)
            ForEach(cacheOverview, id: \.source) { item in
                HStack {
                    Label(cacheName(item.source), systemImage: cacheIcon(item.source))
                    Spacer()
                    Text(item.enabled ? (item.readPermissionExists ? "Разрешено · ручной кэш" : "Доступ изменился") : "Выключено")
                        .font(.caption).foregroundStyle(Theme.secondary)
                    if item.enabled {
                        Button("Очистить") {
                            launch {
                                try await space.disableObservationCache(item.source, confidential: confidential)
                                try await reload()
                            }
                        }.disabled(working || automaticRunning)
                    }
                }
                if let at = item.lastReviewedSnapshot, item.enabled, item.readPermissionExists {
                    Text("Последняя обработка: " + at.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2).foregroundStyle(Theme.secondary)
                }
            }
            Text("Gmail, Календарь и Todoist: откройте соответствующий сервис, разрешите чтение выбранного подключения и обработайте уже загруженный кэш в блоке «Локальное наблюдение». Здесь проверяются только локальные настройки; актуальность подключения не подтверждается.")
                .font(.caption).foregroundStyle(Theme.secondary)
            Text("GitHub: ручной обзор публичного репозитория в отдельном экране, без фоновых обращений. Деятельность Mac: только отдельная добровольная ручная сессия. Прямой доступ к LMS, мобильное устройство, финансовые сервисы и внешние фитнес-сервисы: пока выключены. Диалоги: только сохранённый обычный локальный архив.")
                .font(.callout).foregroundStyle(Theme.secondary)
            Button { stopAutomatic(); workActivityOpen = true } label: { Label("Ручной учёт работы", systemImage: "timer") }
                .buttonStyle(PlanActionStyle()).disabled(confidential || space.networked)
            Text("Нет записи экрана, клавиатуры или микрофона. Нет автоматических уведомлений и действий.").font(.caption)
        }
    }
    private func cacheName(_ source: ObservationCacheSource) -> String {
        switch source { case .gmail: "Gmail"; case .calendar: "Календарь"; case .todoist: "Todoist" }
    }
    private func cacheIcon(_ source: ObservationCacheSource) -> String {
        switch source { case .gmail: "envelope"; case .calendar: "calendar"; case .todoist: "checklist" }
    }

    private func reason(_ value: AttentionReason) -> String {
        switch value {
        case .urgent: "Срочный сигнал"
        case .deadlineNear: "Срок в ближайшие 24 часа"
        case .overdue: "Срок прошёл"
        case .important: "Высокий приоритет"
        case .goal: "Связано с целью"
        case .scheduleConflict: "Пересечение блоков"
        case .repeatedProblem: "Повторяющаяся проблема"
        case .interpretation: "Нужна интерпретация"
        case .localGradeBelowThreshold: "Локальный расчёт ниже заданного порога"
        case .trainingDiaryGap: "Давно нет записи в доступном дневнике"
        case .goalReviewDue: "Наступил срок пересмотра цели"
        }
    }
    private func acknowledge(_ ids: Set<UUID>, page: LocalObservationPage) {
        launch { try await space.acknowledgeLocalObservation(ids, page: page, confidential: confidential); try await reload() }
    }
    @MainActor private func reload() async throws {
        let request = key
        let result = try await space.localObservationPage(confidential: confidential)
        let overview = try await space.observationCacheOverview(confidential: confidential)
        guard !Task.isCancelled, key == request else { return }
        page = result; cacheOverview = overview
    }
    @MainActor private func launch(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !working, !automaticRunning else { return }
        if cadence.enabled { stopAutomatic() }
        working = true; report = nil; issue = nil
        Task { @MainActor in
            defer { working = false }
            do { try await operation() }
            catch { issue = message(error) }
        }
    }
    private func message(_ error: Error) -> String {
        switch error as? ObservationIssue {
        case .capacity: "Снимок превышает вместимость журнала. Данные не заменены."
        case .denied, .staleGrant: "Разрешение недействительно или состояние изменилось. Повторите вручную."
        case .storage, .corruptStore: "Не удалось открыть защищённый журнал. Старые данные не заменены."
        default: "Не удалось обновить наблюдение. Данные не заменены."
        }
    }
}
