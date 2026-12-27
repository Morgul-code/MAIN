import SwiftUI
import MainCore

/// Explicitly opened dashboard. This view does not poll sources, invoke a
/// language model or write to an external service. No background jobs.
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
                    subtitle: "События → внимание → анализ → решение. Сейчас только ручная локальная проверка.",
                    icon: "waveform.path.ecg", tint: Theme.signal)
                DashboardTag(title: "Без сети · 0 вызовов моделей", icon: "lock.shield")
                if confidential || space.networked {
                    DashboardEmpty(title: "Наблюдение недоступно",
                        subtitle: "Откройте обычный локальный профиль MAIN. В конфиденциальном или удалённом режиме данные не читаются.", icon: "lock")
                } else if let page = current {
                    source(page)
                    if page.status.health != .disabled && space.localObservationAvailable {
                        metrics(page)
                        attention(page)
                        pending(page)
                    }
                    futureSources
                } else {
                    if issue == nil { ProgressView("Открываем локальный журнал…") }
                    Button("Повторить") { launch { try await reload() } }
                        .disabled(working)
                }
                if let issue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.warning).font(.callout)
                }
                if let report { Text(report).font(.caption).foregroundStyle(Theme.secondary) }
                if working { ProgressView().controlSize(.small) }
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
                    }.buttonStyle(.borderedProminent).disabled(working || !space.localObservationAvailable)
                } else {
                    Button("Обновить вручную") {
                        launch {
                            let receipt = try await space.refreshLocalObservation(confidential: confidential)
                            try await reload()
                            report = "Новых: \(receipt.accepted) · без изменений: \(receipt.duplicates)"
                        }
                    }.buttonStyle(.borderedProminent).disabled(working || !space.localObservationAvailable)
                    Button("Отключить и очистить") {
                        launch { try await space.disableLocalObservation(confidential: confidential); try await reload() }
                    }.disabled(working)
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
                    subtitle: "Это касается последнего ручного снимка, а не всего расписания.", icon: "checkmark.circle")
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
                    }.disabled(working)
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
                        Button("Просмотрено") { acknowledge([row.event.id], page: page) }.disabled(working)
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
                    Label(item.source == .gmail ? "Gmail" : "Календарь",
                          systemImage: item.source == .gmail ? "envelope" : "calendar")
                    Spacer()
                    Text(item.enabled ? (item.readPermissionExists ? "Разрешено · ручной кэш" : "Доступ изменился") : "Выключено")
                        .font(.caption).foregroundStyle(Theme.secondary)
                    if item.enabled {
                        Button("Очистить") {
                            launch {
                                try await space.disableObservationCache(item.source, confidential: confidential)
                                try await reload()
                            }
                        }.disabled(working)
                    }
                }
                if let at = item.lastReviewedSnapshot, item.enabled, item.readPermissionExists {
                    Text("Последняя обработка: " + at.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2).foregroundStyle(Theme.secondary)
                }
            }
            Text("Gmail и Календарь: откройте соответствующий сервис, разрешите чтение выбранного подключения и обработайте уже загруженный кэш в блоке «Локальное наблюдение». Здесь проверяются только локальные настройки; актуальность подключения не подтверждается.")
                .font(.caption).foregroundStyle(Theme.secondary)
            Text("Todoist, GitHub, университет, macOS, мобильное устройство, финансы, тренировки и диалоги: пока выключены.")
                .font(.callout).foregroundStyle(Theme.secondary)
            Text("Нет записи экрана, клавиатуры или микрофона. Нет автоматических уведомлений и действий.").font(.caption)
        }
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
        guard !working else { return }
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
