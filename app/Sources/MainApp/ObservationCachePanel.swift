import SwiftUI
import MainCore

/// Embedded alongside an already-open source cache. The caller computes the
/// exact live read binding without touching credentials on disk or the network.
struct ObservationCachePanel: View {
    let source: ObservationCacheSource
    let space: Workspace
    let binding: String?
    let cache: ObservationCache?
    let confidential: Bool
    var manualLoadInProgress = false

    @Environment(\.scenePhase) private var scenePhase
    @State private var autoSession: ForegroundCacheSession?
    @State private var autoRunning = false
    @State private var page: ObservationCachePage?
    @State private var pageKey: Key?
    @State private var working = false
    @State private var error: String?
    @State private var report: String?
    @State private var expanded = false
    @State private var actionTask: Task<Void, Never>?
    @State private var actionID = UUID()

    private struct Key: Hashable {
        let identity: UUID
        let generation: Int
        let binding: String?
        let fetched: Date?
        let confidential: Bool
        let loading: Bool
    }
    private var key: Key { .init(identity: space.navigationIdentity, generation: space.generation,
                                binding: binding, fetched: cache?.fetched, confidential: confidential, loading: manualLoadInProgress) }
    private var permitted: Bool {
        guard let binding else { return false }
        return space.canObserveCache(source, binding: binding, confidential: confidential)
    }

    private var autoActive: Bool { expanded && scenePhase == .active && permitted }
    private func scope(_ page: ObservationCachePage) -> ForegroundCacheSession.Scope? {
        guard let binding, let grant = page.grantGeneration else { return nil }
        return .init(profile: space.navigationIdentity, generation: space.generation,
                     binding: binding, grant: grant)
    }

    var body: some View {
        // Repaint only; expired metadata disappears without an API call.
        TimelineView(.periodic(from: .now, by: 15)) { context in
            content(now: context.date)
                .onChange(of: context.date) {
                    if let session = autoSession,
                       !session.current(scope: session.scope, active: autoActive,
                                        monotonic: ProcessInfo.processInfo.systemUptime) {
                        stopAuto(); cancelAction()
                    }
                }
        }
    }

    private func content(now: Date) -> some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Только категории событий, приоритеты и время; без текста, заголовков, отправителей, исходных идентификаторов и запросов моделей.")
                    .font(.caption).foregroundStyle(Theme.secondary)
                if binding == nil {
                    Text("Сначала вручную загрузите список для текущего подключения. Наблюдение не запрашивает его самостоятельно.").font(.caption).foregroundStyle(Theme.secondary)
                } else if !permitted {
                    Text("Сначала разрешите чтение именно этого подключения в «Сервисы агента». Наблюдение не запрашивает доступ или данные самостоятельно.")
                        .font(.caption).foregroundStyle(Theme.warning)
                } else if let page, pageKey == key {
                    let fresh = page.cacheFresh && cache?.fresh(now: now) == true
                    if page.status.health == .disabled {
                        Button("Разрешить наблюдать этот кэш") {
                            run { guard let binding else { throw ObservationIssue.denied }
                                try await space.enableObservationCache(source, binding: binding, confidential: confidential)
                                try await reload()
                            }
                        }.buttonStyle(.bordered)
                    } else {
                        HStack {
                            Button("Обработать загруженный кэш") {
                                stopAuto(); run {
                                    guard let cache, let binding else { throw ObservationIssue.denied }
                                    let receipt = try await space.refreshObservationCache(cache, binding: binding, confidential: confidential)
                                    report = "Новых: \(receipt.accepted), без изменений: \(receipt.duplicates)"
                                    try await reload()
                                }
                            }.buttonStyle(.borderedProminent).disabled(!fresh)
                            Text(fresh ? "Кэш загружен" : "Сначала обновите список в сервисе")
                                .font(.caption).foregroundStyle(Theme.secondary)
                        }
                        if let session = autoSession {
                            Button("Остановить автообработку") { stopAuto(); cancelAction() }
                                .buttonStyle(.bordered)
                            Text("Сессия обработки: \(session.attempts)/12. До 30 минут. Только новые вручную загруженные списки, без сети.")
                                .font(.caption).foregroundStyle(Theme.secondary)
                        } else {
                            Button("Автообработка новых загрузок · 30 мин") {
                                guard autoActive, fresh, let cache, let scope = scope(page) else { return }
                                autoSession = .init(scope: scope, initialFetched: cache.fetched,
                                                    monotonic: ProcessInfo.processInfo.systemUptime)
                            }.buttonStyle(.bordered).disabled(!fresh || !autoActive)
                            Text("При следующей ручной загрузке MAIN обработает метаданные автоматически, пока панель открыта. Не обновляет сам сервис.")
                                .font(.caption).foregroundStyle(Theme.secondary)
                        }
                        if let at = page.status.lastAttempt {
                            Text("Последняя обработка: " + at.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                        }
                        if page.partial { Text("Частичный список: отсутствие записи не означает её удаления, завершения или прочтения.").font(.caption) }
                        if fresh {
                            Text("Непросмотрено: \(page.pending.count) · сигналов: \(page.attention.groups.filter { $0.level != .routine }.count)")
                                .font(.caption.weight(.medium))
                            AttentionInboxView(status: page.status, entries: page.entries, assessment: page.attention, disabled: working) { ids in
                                run {
                                    guard let cache, let binding else { throw ObservationIssue.denied }
                                    try await space.acknowledgeObservationCache(ids, page: page, binding: binding, cache: cache, confidential: confidential)
                                    try await reload()
                                }
                            }
                        }
                    }
                }
                // Owner can clear old/revoked connections even when the current
                // read grant or the fresh cache is no longer available.
                Button("Отключить и очистить наблюдение") {
                    stopAuto(); run { try await space.disableObservationCache(source, confidential: confidential); try await reload() }
                }.disabled(confidential)
                if let error { Text(error).font(.caption).foregroundStyle(Theme.warning) }
                if let report { Text(report).font(.caption).foregroundStyle(Theme.secondary) }
                if working { ProgressView().controlSize(.small) }
            }.disabled(working)
            .padding(.top, 6)
        } label: { Label("Локальное наблюдение · без сети", systemImage: "waveform.path.ecg").font(.caption.weight(.medium)) }
        .task(id: key) {
            if autoRunning { stopAuto() }; cancelAction()
            page = nil; pageKey = nil; report = nil; error = nil
            do {
                try await reload()
                try Task.checkCancellation()
                autoProcess()
            } catch { if !Task.isCancelled { stopAuto() } }
        }
        .onChange(of: scenePhase) { if scenePhase != .active { stopAuto(); cancelAction() } }
        .onChange(of: expanded) { if !expanded { stopAuto(); cancelAction() } }
        .onChange(of: permitted) { if !permitted { stopAuto(); cancelAction(); page = nil; pageKey = nil } }
        .onDisappear { stopAuto(); cancelAction(); page = nil; pageKey = nil }
    }

    @MainActor private func stopAuto() { autoSession = nil; autoRunning = false }

    @MainActor private func autoProcess() {
        guard var session = autoSession else { return }
        guard !working, let page, pageKey == key, let scope = scope(page), let binding,
              session.current(scope: scope, active: autoActive, monotonic: ProcessInfo.processInfo.systemUptime),
              page.status.health == .ready || page.status.health == .idle else { stopAuto(); return }
        // A manually started read may temporarily clear its cache. Never
        // process during that transition or recover an obsolete snapshot.
        if manualLoadInProgress { return }
        guard let cache, cache.source == source, cache.fresh(now: Date()), page.cacheFresh else {
            stopAuto(); return
        }
        guard session.admit(fetched: cache.fetched, scope: scope, active: autoActive,
                            monotonic: ProcessInfo.processInfo.systemUptime) else {
            autoSession = session; return
        }
        autoSession = session; autoRunning = true
        let admittedKey = key
        run {
            defer { autoRunning = false }
            guard autoActive, key == admittedKey, autoSession?.scope == scope else {
                stopAuto(); throw CancellationError()
            }
            do {
                let receipt = try await space.refreshObservationCache(cache, binding: binding,
                    confidential: confidential, expectedGrantGeneration: scope.grant)
                guard !Task.isCancelled, autoActive, key == admittedKey, autoSession?.scope == scope else {
                    stopAuto(); return
                }
                report = "Автообработка: новых \(receipt.accepted), без изменений \(receipt.duplicates)"
                try await reload()
                if session.attempts >= ForegroundCacheSession.limit { stopAuto() }
            } catch { stopAuto(); throw error }
        }
    }

    @MainActor private func reload() async throws {
        let version = key
        guard permitted, let binding else { page = nil; return }
        let value = try await space.observationCachePage(source, binding: binding, cache: cache, confidential: confidential)
        guard key == version, !Task.isCancelled else { return }
        page = value; pageKey = version
    }

    @MainActor private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }
        let id = UUID(); actionID = id; working = true; report = nil; error = nil
        actionTask = Task { @MainActor in
            defer { if actionID == id { working = false; actionTask = nil } }
            do { try Task.checkCancellation(); try await action() }
            catch is CancellationError {}
            catch {
                if actionID == id && !Task.isCancelled {
                    self.error = "Разрешение или кэш изменились либо журнал недоступен. Обновите список вручную."
                }
            }
        }
    }
    @MainActor private func cancelAction() {
        actionID = UUID(); actionTask?.cancel(); actionTask = nil; working = false
    }
}
